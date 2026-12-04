# frozen_string_literal: true

module Brunch
  class CLI
    include WorktreeMode

    PORT_RANGE = Configuration::PORT_RANGE
    CONFIGURATION_KEYS = Configuration::CONFIGURATION_KEYS
    COMMAND_KEYS = Configuration::COMMAND_KEYS

    ConfigurationError = Errors::ConfigurationError
    OperationError = Errors::OperationError

    def initialize(configuration: Configuration.new, state_repository: nil, git_repository: nil, port_allocator: PortAllocator.new,
                   manager_factory: Managers)
      @configuration_service = configuration
      @state_repository = state_repository
      @git_repository = git_repository
      @port_allocator = port_allocator
      @manager_factory = manager_factory
    end

    def self.start(arguments) = new.start(arguments)

    def start(arguments)
      ensure_repository_directory
      dispatch(arguments)
    rescue ConfigurationError, OperationError => error
      Reporter.exit_status(error)
    end

    def ensure_repository_directory
      Dir.chdir(repo_root) unless Dir.pwd == repo_root
    end

    def dispatch(arguments)
      case arguments
      in ["install"] then Hooks.install
      in ["version"] | ["--version"] | ["-v"] then puts Brunch::VERSION
      else
        reconcile_before_command(arguments)
        return worktree_command(arguments)
      end
      0
    end

    def reconcile_before_command(arguments)
      return if %w[branch-deleted branch-settled].include?(arguments.first)

      reconcile_deleted_branches
      reconcile_missing_branches
    end

    private

    def git_repository = @git_repository ||= GitRepository.new

    def git_output(*arguments) = git_repository.git_output(*arguments)

    def repo_root = @repo_root ||= git_repository.root

    def state_root = @state_root ||= git_repository.state_root(repo_root)

    attr_reader :port_allocator

    def build_manager(config) = @manager_factory.build(config)

    def environment_lifecycle
      services = EnvironmentLifecycle::Services.new(
        repo_root: repo_root, state_root: state_root, configuration: @configuration_service,
        state_repository: state_repository, git_repository: git_repository,
        port_allocator: port_allocator, manager_factory: @manager_factory, reporter: Reporter.new
      )
      @environment_lifecycle ||= EnvironmentLifecycle.new(services)
    end

    def branch_reconciler
      services = BranchReconciler::Services.new(
        repo_root: repo_root, state_repository: state_repository,
        git_repository: git_repository, manager_factory: @manager_factory, reporter: Reporter.new
      )
      @branch_reconciler ||= BranchReconciler.new(services)
    end

    def state_repository = @state_repository ||= StateRepository.new(state_root)

    def state = state_repository.read

    def configuration(root: repo_root) = @configuration_service.load(root)
  end
end
