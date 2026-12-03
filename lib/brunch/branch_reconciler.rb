# frozen_string_literal: true

module Brunch
  # Reconciles queued branch deletion and rename events with Git's final refs.
  module BranchReconciler
    def record_deleted_branch(ref, oid)
      git = BranchSettlement.git_ancestor if ENV["BRUNCH_BRANCH_DELETION_HOOK"] == "1"
      token = BranchSettlement.token if git
      recorded = false
      with_state_lock do |data|
        records = data.fetch("worktrees", {}).values
        next unless records.any? { |record| record.fetch("environments", {}).key?(ref) }

        (data["deleted_branches"] ||= {})[ref] = git ? { "oid" => oid, "git" => git, "token" => token } : oid
        recorded = true
      end
      BranchSettlement.spawn_worker(repo_root, ref, token) if recorded && git
    rescue SystemCallError => error
      warn "Could not start branch cleanup worker: #{error.message}; cleanup will run on the next Brunch command."
    end

    def reconcile_deleted_branches
      pending = state.fetch("deleted_branches", {})
      return if pending.empty?

      pending.each_key { |ref| settle_deleted_branch(ref) }
    end

    def settle_deleted_branch(ref, expected_token = nil)
      if expected_token
        queued = state.fetch("deleted_branches", {})[ref]
        return unless queued.is_a?(Hash) && queued["token"] == expected_token

        BranchSettlement.wait_for(queued.fetch("git"))
      end
      state_repository.with_branch_lock(ref) do
        pending = state.fetch("deleted_branches", {})[ref]
        next unless pending
        next if expected_token && (!pending.is_a?(Hash) || pending["token"] != expected_token)

        identity = pending["git"] if pending.is_a?(Hash)
        next if identity && BranchSettlement.running?(identity)

        oid = pending.is_a?(Hash) ? pending.fetch("oid") : pending
        refs = local_branch_refs
        unless refs.include?("refs/heads/#{ref}")
          renamed = renamed_branch(ref, oid, refs)
          next if renamed == :unknown

          renamed ? rename_branch_environments(ref, renamed, replace_existing: pending.is_a?(Hash)) : remove_branch_environments(ref)
        end
        with_state_lock do |data|
          current = data.fetch("deleted_branches", {})[ref]
          data.fetch("deleted_branches").delete(ref) if current == pending
        end
      end
    end

    def reconcile_missing_branches
      data = state
      names = data.fetch("worktrees", {}).values.flat_map { |record| record.fetch("environments", {}).keys }.uniq
      names -= data.fetch("deleted_branches", {}).keys
      names.reject! { |ref| ref.start_with?("detached-") }
      return if names.empty?

      refs = local_branch_refs
      names.each do |ref|
        next if refs.include?("refs/heads/#{ref}")

        renamed = renamed_branch(ref, nil, refs)
        next if renamed == :unknown

        renamed ? rename_branch_environments(ref, renamed, replace_existing: true) : remove_branch_environments(ref)
      end
    end

    def local_branch_refs = git_repository.local_branch_refs

    def renamed_branch(old_ref, old_oid, refs) = git_repository.renamed_branch(old_ref, old_oid, refs)

    def rename_branch_environments(old_ref, new_ref, replace_existing: false)
      records = state.fetch("worktrees", {}).values
      return unless records.any? { |record| record.fetch("environments", {}).key?(old_ref) }

      remove_branch_environments(new_ref) if replace_existing
      state.fetch("worktrees", {}).each_key do |id|
        with_worktree_lock(id) do
          with_state_lock do |data|
            record = data.fetch("worktrees", {})[id]
            next unless record

            environments = record.fetch("environments", {})
            next unless environments.key?(old_ref) && !environments.key?(new_ref)

            entry = environments.delete(old_ref)
            entry["ref"] = new_ref
            environments[new_ref] = entry
            record["current"] = new_ref if record["current"] == old_ref
          end
        end
      end
    end

    def remove_branch_environments(ref)
      state.fetch("worktrees", {}).each_key do |id|
        with_worktree_lock(id) do
          record = state.fetch("worktrees", {})[id]
          entry = record&.fetch("environments", {})&.[](ref)
          next unless entry

          abort "Could not remove environment #{ref}." unless worktree_manager(entry).remove(entry)

          with_state_lock do |data|
            record = data.fetch("worktrees").fetch(id)
            record.fetch("environments").delete(ref)
            record["current"] = nil if record["current"] == ref
            data.fetch("worktrees").delete(id) if record.fetch("environments").empty?
          end
          puts "Removed Brunch environment for deleted branch #{ref}."
        end
      end
    end
  end
end
