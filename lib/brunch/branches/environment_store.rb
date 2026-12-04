# frozen_string_literal: true

module Brunch
  module Branches
    # Updates recorded environments after a branch is renamed or deleted.
    class EnvironmentStore
      Rename = Struct.new(:old_ref, :new_ref, :replace_existing) do
        def prepare(store)
          store.remove(new_ref) if replace_existing
        end

        def update(record)
          return unless record

          environments = record.fetch("environments", {})
          return unless environments.key?(old_ref) && !environments.key?(new_ref)

          rename_entry(environments)
          record["current"] = new_ref if record["current"] == old_ref
        end

        def rename_entry(environments)
          entry = environments.delete(old_ref)
          entry["ref"] = new_ref
          environments[new_ref] = entry
        end
      end

      Branch = Struct.new(:id, :ref)

      def initialize(state_repository, manager_factory, reporter)
        @state_repository = state_repository
        @manager_factory = manager_factory
        @reporter = reporter
      end

      def self.any?(data, ref)
        data.fetch("worktrees", {}).values.any? { |record| record.fetch("environments", {}).key?(ref) }
      end

      def rename(old_ref, new_ref, replace_existing: false)
        return unless self.class.any?(state, old_ref)

        request = Rename.new(old_ref, new_ref, replace_existing)
        request.prepare(self)
        state.fetch("worktrees", {}).each_key { |id| rename_worktree(id, request) }
      end

      def remove(ref)
        state.fetch("worktrees", {}).each_key { |id| remove_worktree_branch(Branch.new(id, ref)) }
      end

      def self.remove_record_entry(record, ref)
        environments = record.fetch("environments")
        environments.delete(ref)
        record["current"] = nil if record["current"] == ref
        environments.empty?
      end

      private

      def rename_worktree(id, request)
        with_worktree_lock(id) do
          @state_repository.with_state_lock { |data| request.update(data.fetch("worktrees", {})[id]) }
        end
      end

      def remove_worktree_branch(branch)
        with_worktree_lock(branch.id) { remove_locked(branch) }
      end

      def remove_locked(branch)
        ref = branch.to_h.fetch(:ref)
        entry = branch_entry(branch)
        return unless entry

        remove_entry!(entry, ref)
        finish_removal(branch)
      end

      def remove_entry!(entry, ref)
        return if @manager_factory.build(entry.fetch("configuration")).remove(entry)

        raise Brunch::Runtime::Errors::OperationError,
              "Could not remove environment #{ref}."
      end

      def finish_removal(branch)
        @state_repository.with_state_lock { |data| remove_record_branch(data, branch) }
        @reporter.notice("Removed Brunch environment for deleted branch #{branch.ref}.")
      end

      def branch_entry(branch)
        id, ref = branch.to_h.fetch_values(:id, :ref)
        record = state.fetch("worktrees", {})[id]
        record && record.fetch("environments", {})[ref]
      end

      def remove_record_branch(data, branch)
        id, ref = branch.to_h.fetch_values(:id, :ref)
        worktrees = data.fetch("worktrees")
        record = worktrees.fetch(id)
        worktrees.delete(id) if self.class.remove_record_entry(record, ref)
      end

      def state = @state_repository.read

      def with_worktree_lock(id, &) = @state_repository.with_worktree_lock(id, &)
    end
  end
end
