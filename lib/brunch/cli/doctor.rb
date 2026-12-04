# frozen_string_literal: true

module Brunch
  class CLI
    # Reports runtime and recorded-state diagnostics without printing them.
    class Doctor
      PortDiagnostics = Struct.new(:ports) do
        def checks
          {
            "Unique ports" => ports.uniq.size == ports.size,
            "Port range" => ports.all? { |port| Brunch::Runtime::Configuration::PORT_RANGE.cover?(port) }
          }
        end
      end

      # Diagnostics need six independent inputs, kept explicit for testability.
      # :reek:LongParameterList
      def initialize(repo_root:, git_repository:, state_repository:, configuration:, manager_factory:, port_allocator:)
        @repo_root = repo_root
        @git_repository = git_repository
        @state_repository = state_repository
        @configuration = configuration
        @manager_factory = manager_factory
        @port_allocator = port_allocator
      end

      def checks
        data = @state_repository.read
        runtime_checks.merge(state_checks(data))
      end

      private

      def runtime_checks
        config = @configuration.load(@repo_root)
        {
          "Git worktree" => !@git_repository.worktree_identity(@repo_root).empty?,
          "git-hooks-ext" => system("ghe", "--version", out: File::NULL, err: File::NULL),
          "Brunch hooks" => brunch_hooks?,
          "Configuration" => !config.nil?,
          "Manager" => @manager_factory.build(config).available?
        }
      end

      def brunch_hooks?
        hooks_dir = @git_repository.git_output("rev-parse", "--git-path", "hooks")
        Hooks::EVENTS.all? do |event|
          path = File.join(hooks_dir, event)
          File.file?(path) && File.read(path).include?("Brunch::Hooks.dispatch")
        end
      end

      def state_checks(data)
        ports = @port_allocator.assigned_ports(data)
        paths = @git_repository.worktree_paths
        PortDiagnostics.new(ports).checks.merge(
          {
            "Git worktree paths" => data.fetch("worktrees", {}).values.all? do |record|
              paths.include?(record.fetch("path"))
            end
          }
        )
      end
    end
  end
end
