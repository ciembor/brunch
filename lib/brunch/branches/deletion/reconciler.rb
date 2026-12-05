# frozen_string_literal: true

module Brunch
  module Branches
    module Deletion
      # Settles queued branch deletions after Git finishes updating refs.
      class Reconciler
        # Keep event settlement dependencies explicit at the application boundary.
        # :reek:LongParameterList
        def initialize(repo_root:, state_repository:, git_repository:, environment_store:, settlement:, reporter:)
          @repo_root = repo_root
          @state_repository = state_repository
          @git_repository = git_repository
          @environment_store = environment_store
          @settlement = settlement
          @reporter = reporter
        end

        def record_deleted_branch(ref, oid)
          event = deletion_event(ref, oid)
          recorded = queue_deletion(event)
          settlement.spawn_worker(@repo_root, ref, event.token) if recorded && event.git
        rescue SystemCallError => error
          @reporter.warning("Could not start branch cleanup worker: #{error.message}; cleanup will run on the next Brunch command.")
        end

        def reconcile_deleted_branches
          pending = state.fetch("deleted_branches", {})
          return if pending.empty?

          pending.each_key { |ref| settle_deleted_branch(ref) }
        end

        def settle_deleted_branch(ref, expected_token = nil)
          if expected_token
            queued = pending_deletion(ref)
            return unless queued.token == expected_token

            settlement.wait_for(queued.identity)
          end
          @state_repository.with_branch_lock(ref) { settle_locked(SettlementRequest.new(ref: ref, token: expected_token)) }
        end

        private

        attr_reader :settlement

        def deletion_event(ref, oid)
          git = settlement.git_ancestor if ENV["BRUNCH_BRANCH_DELETION_HOOK"] == "1"
          Event.new(ref: ref, oid: oid, git: git, token: git && settlement.token)
        end

        def queue_deletion(event)
          @state_repository.with_state_lock { |data| event.queue_in(data) }
        end

        def pending_deletion(ref) = Record.new(ref: ref, value: state.fetch("deleted_branches", {})[ref])

        def settle_locked(request)
          request = request.with_deletion(pending_deletion(request.ref))
          return unless request.valid?
          return if request.deletion.running?(settlement)

          clear_deletion(request) if reconcile_deleted_ref(request)
        end

        def reconcile_deleted_ref(request)
          renamed = request.target(@git_repository)
          return true if renamed == :present
          return false if renamed == :unknown

          reconcile_renamed_ref(request, renamed)
          true
        end

        def reconcile_renamed_ref(request, renamed)
          ref = request.ref
          renamed ? @environment_store.rename(ref, renamed, replace_existing: request.deletion.queued?) : @environment_store.remove(ref)
        end

        def clear_deletion(request)
          @state_repository.with_state_lock { |data| request.clear_from(data) }
        end

        def state = @state_repository.read
      end
    end
  end
end
