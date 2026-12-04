# frozen_string_literal: true

module Brunch
  # The remaining command methods move to CommandRouter in the next stage.
  # :reek:TooManyMethods
  class CLI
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

      branch_reconciler.reconcile_deleted_branches
      branch_reconciler.reconcile_missing_branches
    end

    private

    def worktree_command(arguments) = command_router.dispatch(arguments)

    def command_router
      @command_router ||= CommandRouter.new(
        repo_root: repo_root, lifecycle: environment_lifecycle, branch_reconciler: branch_reconciler,
        git_repository: git_repository, state_repository: state_repository,
        manager_factory: @manager_factory, doctor: doctor
      )
    end

    def doctor
      @doctor ||= Doctor.new(
        repo_root: repo_root, git_repository: git_repository, state_repository: state_repository,
        configuration: @configuration_service, manager_factory: @manager_factory, port_allocator: port_allocator
      )
    end

    def git_repository = @git_repository ||= GitRepository.new

    def git_output(*arguments) = git_repository.git_output(*arguments)

    def repo_root = @repo_root ||= git_repository.root

    def state_root = @state_root ||= git_repository.state_root(repo_root)

    attr_reader :port_allocator

    def build_manager(config) = @manager_factory.build(config)

    def environment_lifecycle
      @environment_lifecycle ||= EnvironmentLifecycle.new(activator: worktree_activator, maintenance: worktree_maintenance)
    end

    def worktree_activator
      @worktree_activator ||= WorktreeActivator.new(
        configuration: @configuration_service, git_repository: git_repository,
        state_repository: state_repository, manager_factory: @manager_factory,
        activation_store: activation_store, activation_flow: activation_flow
      )
    end

    def worktree_maintenance
      @worktree_maintenance ||= WorktreeMaintenance.new(
        state_repository: state_repository, git_repository: git_repository,
        manager_factory: @manager_factory, activator: worktree_activator, reporter: reporter
      )
    end

    def activation_store
      @activation_store ||= WorktreeActivationStore.new(state_repository: state_repository, port_allocator: port_allocator)
    end

    def activation_flow
      @activation_flow ||= WorktreeActivationFlow.new(
        state_root: state_root, git_repository: git_repository, manager_factory: @manager_factory,
        activation_store: activation_store, compose_renderer: compose_renderer, reporter: reporter
      )
    end

    def compose_renderer
      @compose_renderer ||= ComposeRenderer.new(state_repository, port_allocator, git_repository)
    end

    def branch_reconciler
      @branch_reconciler ||= BranchReconciler.new(
        state_repository: state_repository, git_repository: git_repository,
        environment_store: branch_environment_store, deletion_reconciler: branch_deletion_reconciler
      )
    end

    def branch_environment_store
      @branch_environment_store ||= BranchEnvironmentStore.new(state_repository, @manager_factory, reporter)
    end

    def branch_deletion_reconciler
      @branch_deletion_reconciler ||= BranchDeletionReconciler.new(
        repo_root: repo_root, state_repository: state_repository, git_repository: git_repository,
        environment_store: branch_environment_store, settlement: BranchSettlement, reporter: reporter
      )
    end

    def reporter = @reporter ||= Reporter.new

    def state_repository = @state_repository ||= StateRepository.new(state_root)

    def state = state_repository.read

    def configuration(root: repo_root) = @configuration_service.load(root)
  end
end
