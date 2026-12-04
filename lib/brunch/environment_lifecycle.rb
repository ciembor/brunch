# frozen_string_literal: true

module Brunch
  # Provides the environment operations used by worktree commands.
  class EnvironmentLifecycle
    Services = Struct.new(:repo_root, :state_root, :configuration, :state_repository, :git_repository,
                          :port_allocator, :manager_factory, :reporter, keyword_init: true)

    def initialize(services)
      @services = services
    end

    def worktree_manager(entry) = @services.manager_factory.build(entry.fetch("configuration"))

    def current_worktree_entry(data, path = @services.repo_root)
      id = @services.git_repository.worktree_identity(path)
      record = data.fetch("worktrees", {})[id]
      return [nil, nil] unless record

      [record, record.fetch("environments", {})[record["current"]]]
    end

    def render_compose_ports(path, entry, manager) = activator.render_compose_ports(path, entry, manager)

    def worktree_activate(path, force: false) = activator.worktree_activate(path, force: force)

    def worktree_stop(path) = maintenance.worktree_stop(path)

    def worktree_remove(path) = maintenance.worktree_remove(path)

    def worktree_move(old_path, new_path) = maintenance.worktree_move(old_path, new_path)

    def worktree_repair(path) = maintenance.worktree_repair(path)

    def worktree_cleanup = maintenance.worktree_cleanup

    private

    def activator = @activator ||= WorktreeActivator.new(@services)

    def maintenance = @maintenance ||= WorktreeMaintenance.new(@services, self)
  end
end
