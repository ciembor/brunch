# frozen_string_literal: true

module Brunch
  # Provides the environment operations used by worktree commands.
  class EnvironmentLifecycle
    def initialize(activator:, maintenance:)
      @activator = activator
      @maintenance = maintenance
    end

    def worktree_activate(path, force: false) = @activator.worktree_activate(path, force: force)

    def worktree_stop(path) = @maintenance.worktree_stop(path)

    def worktree_remove(path) = @maintenance.worktree_remove(path)

    def worktree_move(old_path, new_path) = @maintenance.worktree_move(old_path, new_path)

    def worktree_repair(path) = @maintenance.worktree_repair(path)

    def worktree_cleanup = @maintenance.worktree_cleanup
  end
end
