# frozen_string_literal: true

module Brunch
  module Branches
    # Updates recorded environments after a branch is renamed or deleted.
    class EnvironmentStore
      class Rename
        attr_reader :old_ref, :new_ref, :replace_existing

        def initialize(old_ref:, new_ref:, replace_existing:)
          @old_ref = old_ref.dup.freeze
          @new_ref = new_ref.dup.freeze
          @replace_existing = replace_existing
          freeze
        end

        def ==(other)
          other.instance_of?(self.class) && [old_ref, new_ref, replace_existing] == [other.old_ref, other.new_ref, other.replace_existing]
        end
        alias eql? ==

        def hash = [self.class, old_ref, new_ref, replace_existing].hash

        def prepare(store)
          store.remove(new_ref) if replace_existing
        end

        def update(record)
          return unless applicable?(record)

          Brunch::State::WorktreeRecord.new(record).rename_environment!(old_ref, new_ref)
        end

        def applicable?(record)
          return false unless record

          environments = record.fetch("environments", {})
          environments.key?(old_ref) && !environments.key?(new_ref)
        end
      end

      class Branch
        attr_reader :id, :ref

        def initialize(id:, ref:)
          @id = id.dup.freeze
          @ref = ref.dup.freeze
          freeze
        end

        def ==(other) = other.instance_of?(self.class) && [id, ref] == [other.id, other.ref]
        alias eql? ==

        def hash = [self.class, id, ref].hash
      end

      def initialize(state_repository, manager_factory, reporter)
        @state_repository = state_repository
        @manager_factory = manager_factory
        @reporter = reporter
      end

      def self.any?(data, ref)
        data.fetch("worktrees", {}).values.any? { |record| record.fetch("environments", {}).key?(ref) }
      end

      # The snapshot is read once so unaffected worktrees are not written.
      # :reek:TooManyStatements
      def rename(old_ref, new_ref, replace_existing: false)
        snapshot = @state_repository.read
        return unless self.class.any?(snapshot, old_ref)

        request = Rename.new(old_ref: old_ref, new_ref: new_ref, replace_existing: replace_existing)
        request.prepare(self)
        snapshot.fetch("worktrees", {}).each_key { |id| rename_worktree(id, request) }
      end

      def remove(ref)
        @state_repository.read.fetch("worktrees", {}).each_key { |id| remove_worktree_branch(Branch.new(id: id, ref: ref)) }
      end

      def self.remove_record_entry(record, ref)
        Brunch::State::WorktreeRecord.new(record).remove_environment!(ref)
      end

      private

      def rename_worktree(id, request)
        with_worktree_lock(id) do
          next unless request.applicable?(@state_repository.read.fetch("worktrees", {})[id])

          @state_repository.with_state_lock { |data| request.update(data.fetch("worktrees", {})[id]) }
        end
      end

      def remove_worktree_branch(branch)
        with_worktree_lock(branch.id) { remove_locked(branch) }
      end

      def remove_locked(branch)
        ref = branch.ref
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

      # :reek:FeatureEnvy
      def branch_entry(branch)
        id = branch.id
        ref = branch.ref
        record = @state_repository.read.fetch("worktrees", {})[id]
        record && record.fetch("environments", {})[ref]
      end

      def remove_record_branch(data, branch)
        id = branch.id
        ref = branch.ref
        worktrees = data.fetch("worktrees")
        record = worktrees.fetch(id)
        worktrees.delete(id) if self.class.remove_record_entry(record, ref)
      end

      def with_worktree_lock(id, &) = @state_repository.with_worktree_lock(id, &)
    end
  end
end
