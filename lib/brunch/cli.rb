# frozen_string_literal: true

module Brunch
  class CLI
    include WorktreeMode

    PORT_RANGE = Configuration::PORT_RANGE
    CONFIGURATION_KEYS = Configuration::CONFIGURATION_KEYS
    COMMAND_KEYS = Configuration::COMMAND_KEYS

    ConfigurationError = Errors::ConfigurationError
    OperationError = Errors::OperationError

    def initialize(configuration: Configuration.new, state_repository: nil, git_repository: nil, port_allocator: PortAllocator.new)
      @configuration_service = configuration
      @state_repository = state_repository
      @git_repository = git_repository
      @port_allocator = port_allocator
    end

    def self.start(arguments) = new.start(arguments)

    def start(arguments)
      Dir.chdir(repo_root) unless Dir.pwd == repo_root
      case arguments
      in ["install"] then Hooks.install
      in ["version"] | ["--version"] | ["-v"] then puts Brunch::VERSION
      else
        unless %w[branch-deleted branch-settled].include?(arguments.first)
          reconcile_deleted_branches
          reconcile_missing_branches
        end
        return worktree_command(arguments)
      end
      0
    rescue ConfigurationError => error
      warn error.message
      64
    rescue OperationError => error
      warn error.message
      1
    end

    private

    def git_repository = @git_repository ||= GitRepository.new

    def git_output(*arguments) = git_repository.git_output(*arguments)

    def repo_root = @repo_root ||= git_repository.root

    def state_root = @state_root ||= git_repository.state_root(repo_root)

    attr_reader :port_allocator

    def state_repository = @state_repository ||= StateRepository.new(state_root)

    def state_path = state_repository.path

    def state = state_repository.read

    def save_state(value) = state_repository.write(value)

    def configuration(root: repo_root) = @configuration_service.load(root)

    def validate_configuration!(configured) = @configuration_service.validate_configuration!(configured)

    def preferred_port = configuration.fetch("preferred_port")

    def archive_ref(ref, destination) = git_repository.archive_ref(ref, destination)

    def color(text, code)
      return text unless $stdout.tty?

      "\e[#{code}m#{text}\e[0m"
    end
  end
end
