# frozen_string_literal: true

module Brunch
  # Supplies state, Git, and lifecycle services to worktree maintenance.
  class WorktreeContext
    def initialize(services, lifecycle)
      @services = services
      @lifecycle = lifecycle
    end

    def reporter = @services.reporter
    def worktree_manager(entry) = @lifecycle.worktree_manager(entry)
    def current_worktree_entry(data, path) = @lifecycle.current_worktree_entry(data, path)
    def worktree_activate(path, force: false) = @lifecycle.worktree_activate(path, force: force)
    def state = @services.state_repository.read
    def with_state_lock(&) = @services.state_repository.with_state_lock(&)
    def with_worktree_lock(id, &) = @services.state_repository.with_worktree_lock(id, &)
    def worktree_identity(path) = @services.git_repository.worktree_identity(path)
    def canonical_worktree_path(path) = @services.git_repository.canonical_worktree_path(path)
    def worktree_paths = @services.git_repository.worktree_paths

    def worktree_id_at(path)
      state.fetch("worktrees", {}).find { |_id, record| record["path"] == path }&.first
    end

    def current_identities(paths)
      paths.each_with_object({}) do |path, result|
        result[worktree_identity(path)] = path if File.directory?(path)
      end
    end
  end
end
