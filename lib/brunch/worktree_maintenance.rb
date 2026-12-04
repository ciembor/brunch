# frozen_string_literal: true

module Brunch
  # Carries the destination of one worktree relocation.
  WorktreeMove = Struct.new(:id, :path) do
    def update_record(data)
      record = data.fetch("worktrees").fetch(id)
      record["path"] = path
      record.fetch("environments").each_value { |entry| update_entry(entry) }
    end

    def update_entry(entry)
      entry.update("snapshot" => path, "status" => "stopped")
    end
  end

  # Stops, moves, repairs, and removes recorded worktree environments.
  class WorktreeMaintenance
    CleanupSnapshot = Struct.new(:identities, :paths)

    def initialize(services, lifecycle)
      @context = WorktreeContext.new(services, lifecycle)
    end

    def worktree_stop(path)
      id = @context.worktree_identity(path)
      @context.with_worktree_lock(id) { @context.with_state_lock { |data| stop_current(data, path) } }
    end

    def stop_current(data, path)
      _record, entry = @context.current_worktree_entry(data, path)
      raise Errors::OperationError, "No Brunch environment in this worktree." unless entry

      stop_entry!(entry)
    end

    def stop_entry!(entry)
      project = entry.fetch("project")
      raise Errors::OperationError, "Could not stop #{project}." unless @context.worktree_manager(entry).stop(entry)

      entry["status"] = "stopped"
      @context.reporter.notice("Stopped #{project}.")
    end

    def worktree_remove(path)
      path = @context.canonical_worktree_path(path)
      id = @context.worktree_id_at(path)
      return unless id

      @context.with_worktree_lock(id) { remove_locked(id, path) }
    end

    def remove_locked(id, path)
      record = @context.state.fetch("worktrees", {})[id]
      return unless record

      remove_record(id, record)
      @context.reporter.notice("Removed Brunch environments for #{path}.")
    end

    def remove_record(id, record)
      record.fetch("environments").each { |ref, entry| remove_environment(id, ref, entry) }
      @context.with_state_lock { |locked| locked.fetch("worktrees").delete(id) }
    end

    def remove_environment(id, ref, entry)
      raise Errors::OperationError, "Could not remove environment #{ref}." unless @context.worktree_manager(entry).remove(entry)

      @context.with_state_lock { |locked| locked.fetch("worktrees").fetch(id).fetch("environments").delete(ref) }
    end

    def worktree_move(old_path, new_path)
      old_path = @context.canonical_worktree_path(old_path)
      new_path = File.realpath(new_path)
      id = @context.worktree_id_at(old_path)
      return @context.worktree_activate(new_path) unless id

      move_known(WorktreeMove.new(id, new_path))
    end

    def move_known(move)
      @context.with_worktree_lock(move.id) { move_locked(move) }
      @context.worktree_activate(move.path, force: true)
    end

    def move_locked(move)
      record = @context.state.fetch("worktrees").fetch(move.id)
      record.fetch("environments").each_value { |entry| stop_for_move(entry) }
      @context.with_state_lock { |locked| move.update_record(locked) }
    end

    def stop_for_move(entry)
      return unless entry["status"] == "running"

      raise Errors::OperationError, "Could not stop environment during worktree move." unless @context.worktree_manager(entry).stop(entry)
    end

    def worktree_repair(path)
      path = File.realpath(path)
      record = @context.state.fetch("worktrees", {})[@context.worktree_identity(path)]
      recorded_path = record&.fetch("path")
      if recorded_path && recorded_path != path
        worktree_move(recorded_path, path)
      else
        @context.worktree_activate(path)
      end
    end

    def worktree_cleanup
      paths = @context.worktree_paths
      snapshot = CleanupSnapshot.new(@context.current_identities(paths), paths)
      @context.state.fetch("worktrees", {}).each { |id, record| reconcile_worktree(id, record, snapshot) }
    end

    def reconcile_worktree(id, record, snapshot)
      snapshot => { identities:, paths: }
      path = record.fetch("path")
      actual_path = identities[id]
      if actual_path && actual_path != path
        worktree_move(path, actual_path)
      elsif !paths.include?(path)
        worktree_remove(path)
      end
    end
  end
end
