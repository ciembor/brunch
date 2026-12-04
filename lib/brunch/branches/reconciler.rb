# frozen_string_literal: true

module Brunch
  module Branches
    # Reconciles branch names in recorded worktree environments.
    class Reconciler
      def initialize(state_repository:, git_repository:, environment_store:, deletion_reconciler:)
        @state_repository = state_repository
        @git_repository = git_repository
        @environment_store = environment_store
        @deletion_reconciler = deletion_reconciler
      end

      def record_deleted_branch(ref, oid) = deletion_reconciler.record_deleted_branch(ref, oid)

      def reconcile_deleted_branches = deletion_reconciler.reconcile_deleted_branches

      def settle_deleted_branch(ref, expected_token = nil) = deletion_reconciler.settle_deleted_branch(ref, expected_token)

      def reconcile_missing_branches
        names = self.class.missing_branch_names(@state_repository.read)
        return if names.empty?

        refs = local_branch_refs
        names.each { |ref| reconcile_branch_ref(ref, refs) }
      end

      def self.missing_branch_names(data)
        names = data.fetch("worktrees", {}).values.flat_map { |record| record.fetch("environments", {}).keys }.uniq
        deleted = data.fetch("deleted_branches", {}).keys
        (names - deleted).reject { |ref| ref.start_with?("detached-") }
      end

      private

      def local_branch_refs = @git_repository.local_branch_refs

      def renamed_branch(old_ref, old_oid, refs) = @git_repository.renamed_branch(old_ref, old_oid, refs)

      def rename_branch_environments(old_ref, new_ref, replace_existing: false)
        environment_store.rename(old_ref, new_ref, replace_existing: replace_existing)
      end

      def remove_branch_environments(ref) = environment_store.remove(ref)

      attr_reader :environment_store, :deletion_reconciler

      def reconcile_branch_ref(ref, refs)
        return if refs.include?("refs/heads/#{ref}")

        renamed = renamed_branch(ref, nil, refs)
        return if renamed == :unknown

        renamed ? rename_branch_environments(ref, renamed, replace_existing: true) : remove_branch_environments(ref)
      end
    end
  end
end
