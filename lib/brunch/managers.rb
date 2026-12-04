# frozen_string_literal: true

require "fileutils"
require "open3"
require "socket"
require_relative "errors"
require_relative "reporter"

module Brunch
  module Managers
    # Checks whether a TCP or UDP address can be bound by the local host.
    class PortProbe
      def initialize(port, protocol, host_ip)
        @port = port
        @protocol = protocol
        @host_ip = host_ip
      end

      def available?
        socket = Socket.new(address_family, socket_type, 0)
        socket.bind(Socket.sockaddr_in(@port, address))
        socket.listen(1) if socket_type == Socket::SOCK_STREAM
        true
      rescue Errno::EADDRINUSE, Errno::EACCES, Errno::EADDRNOTAVAIL, Errno::EAFNOSUPPORT, SocketError
        false
      ensure
        socket&.close
      end

      def address = @host_ip.empty? ? "0.0.0.0" : @host_ip
      def address_family = address.include?(":") ? Socket::AF_INET6 : Socket::AF_INET
      def socket_type = @protocol == "udp" ? Socket::SOCK_DGRAM : Socket::SOCK_STREAM
    end

    # Copies the Compose file into a managed control directory when needed.
    class ComposePreparation
      def initialize(entry, auto_ports)
        @entry = entry
        @auto_ports = auto_ports
      end

      def prepare
        source = source_file
        raise Errors::OperationError, "Missing #{@entry.fetch('compose_file')} in #{@entry.fetch('snapshot')}." unless File.file?(source)
        return true if @auto_ports

        copy(source)
        true
      end

      def source_file
        snapshot, compose_file = @entry.values_at("snapshot", "compose_file")
        File.join(snapshot, compose_file)
      end

      def copy(source)
        destination = File.join(@entry.fetch("control"), @entry.fetch("compose_file"))
        FileUtils.mkdir_p(File.dirname(destination))
        FileUtils.cp(source, destination)
      end
    end

    # Checks ports already published by a Compose engine.
    class PublishedPorts
      def initialize(port, protocol, host_ip)
        @port = port
        @protocol = protocol
        @host_ip = host_ip
      end

      def conflict?(output)
        output.scan(%r{([^,\s]+?):(\d+)->\d+/(tcp|udp)}).any? do |address, mapped_port, mapped_protocol|
          mapped_port.to_i == @port && mapped_protocol == @protocol && host_ip_conflict?(address)
        end
      end

      def host_ip_conflict?(bound)
        return true if @host_ip.empty? || %w[0.0.0.0 ::].include?(bound)

        ipv6_address = bound.include?(":")
        bound == @host_ip || (@host_ip == "0.0.0.0" && !ipv6_address) || (@host_ip == "::" && ipv6_address)
      end
    end

    class Base
      attr_reader :configuration

      private attr_reader :reporter

      def self.supports_auto_ports? = false

      def self.configuration_keys = []

      def self.validate_configuration!(_configuration) = true

      def initialize(configuration, reporter = Reporter.new)
        @configuration = configuration
        @reporter = reporter
      end

      def available? = true

      def create(_entry) = true

      def start(_entry)
        raise NotImplementedError
      end

      def prepare_environment(_entry, **_options) = true

      def resume(entry, &) = start(entry, &)

      def environment(entry)
        self.class.environment(entry)
      end

      def self.environment(entry)
        {
          "BRUNCH_REF" => entry.fetch("ref", ""),
          "BRUNCH_PORT" => entry.fetch("port").to_s,
          "BRUNCH_PROJECT" => entry.fetch("project"),
          "BRUNCH_SNAPSHOT" => entry.fetch("snapshot")
        }
      end

      def port_available?(port, protocol: "tcp", host_ip: "")
        self.class.port_available?(port, protocol: protocol, host_ip: host_ip)
      end

      def self.port_available?(port, protocol: "tcp", host_ip: "") = PortProbe.new(port, protocol, host_ip).available?

      def stop(_entry)
        raise NotImplementedError
      end

      def status(_entry) = "unknown"

      def healthy?(_entry) = false

      def logs(_entry, *_arguments)
        @reporter.warning("Logs are not supported by this manager.")
        false
      end

      def reset(entry)
        return false unless stop(entry)

        remove_managed_files(entry)
        true
      end

      def remove(entry)
        return false unless stop(entry)

        remove_managed_files(entry)
        true
      end

      def remove_managed_files(entry)
        self.class.remove_managed_files(entry)
      end

      def self.remove_managed_files(entry)
        target = entry["source_type"] == "worktree" ? entry["control"] : entry.fetch("snapshot")
        FileUtils.rm_rf(target) if target
      end
    end

    # Shared lifecycle and rendering operations for Compose engines.
    class ComposeManager < Base
      def self.supports_auto_ports? = true

      def self.validate_configuration!(configuration)
        compose_file = configuration["compose_file"]
        return if compose_file.is_a?(String) && !compose_file.empty?

        raise Errors::ConfigurationError, "compose_file must be a non-empty string."
      end

      def prepare_environment(entry, auto_ports:)
        self.class.prepare_environment(entry, auto_ports: auto_ports)
      end

      def self.prepare_environment(entry, auto_ports:)
        ComposePreparation.new(entry, auto_ports).prepare
      end

      def start(entry) = compose(entry, "up", "--detach", "--build", "--remove-orphans")

      def resume(entry)
        return false unless compose(entry, "start")

        # Compose can report success even when the application exits immediately.
        3.times do
          sleep 0.2
          return false unless healthy?(entry)
        end
        true
      end

      def status(entry)
        return "unavailable" unless available?

        healthy?(entry) ? "running" : "stopped"
      end

      def logs(entry, *arguments)
        arguments = ["--tail", "100"] if arguments.empty?
        compose(entry, "logs", *arguments)
      end

      def render_compose(entry)
        builder = self.class.compose_commands(entry)
        output, error, status = Open3.capture3(environment(entry), *builder.source_command("config"), **builder.source_options)
        return [output, nil] if status.success?

        [nil, error]
      end

      def port_available?(port, protocol: "tcp", host_ip: "")
        ports, = Open3.capture2(*ports_command)
        return false if PublishedPorts.new(port, protocol, host_ip).conflict?(ports)

        super
      end

      def stop(entry)
        available? && compose(entry, "stop")
      end

      def reset(entry)
        return false unless available? && compose(entry, "down", "--remove-orphans")

        remove_managed_files(entry)
        true
      end

      def remove(entry)
        return false unless available? && compose(entry, "down", "--volumes", "--remove-orphans")

        remove_managed_files(entry)
        true
      end

      private

      def compose(entry, *arguments)
        builder = self.class.compose_commands(entry)
        system(environment(entry), *builder.command(*arguments), **builder.options)
      end
    end

    class DockerCompose < ComposeManager
      def available?
        system("docker", "info", out: File::NULL, err: File::NULL)
      end

      def healthy?(entry)
        return false unless available?

        output, status = Open3.capture2(*self.class.compose_commands(entry).command("ps", "--status", "running", "--quiet"))
        status.success? && !output.strip.empty?
      end

      def self.compose_commands(entry) = ComposeCommands::Docker.new(entry)

      private

      def ports_command = ["docker", "ps", "--format", "{{.Ports}}"]
    end

    class PodmanCompose < ComposeManager
      def available?
        system("podman", "info", out: File::NULL, err: File::NULL)
      end

      def healthy?(entry)
        return false unless available?

        output, status = Open3.capture2("podman", "ps", "--filter",
                                        "label=com.docker.compose.project=#{entry.fetch('project')}", "--quiet")
        status.success? && !output.strip.empty?
      end

      def self.compose_commands(entry) = ComposeCommands::Podman.new(entry)

      private

      def ports_command = ["podman", "ps", "--format", "{{.Ports}}"]
    end

    class LocalProcess < Base
      def self.validate_configuration!(configuration)
        command = configuration["command"]
        return if command.is_a?(String) && !command.empty?

        raise Errors::ConfigurationError, "local_process manager requires a non-empty command."
      end

      def start(entry)
        LocalProcessLauncher.new(entry, configuration, environment(entry)).start
        yield entry if block_given?
        true
      end

      def stop(entry)
        LocalProcessState.new(entry, method(:sleep)).stop
      end

      def status(entry) = LocalProcessState.new(entry, method(:sleep)).status

      def healthy?(entry) = LocalProcessState.new(entry, method(:sleep)).running?

      def logs(entry, *arguments)
        return super unless arguments.empty?

        path = entry["log_path"]
        return super unless path && File.file?(path)

        reporter.notice(File.readlines(path).last(100))
        true
      end
    end

    # Runs project-provided commands, making Brunch compatible with tools such
    # as Podman, Kubernetes wrappers, Foreman, or custom process supervisors.
    class Command < Base
      COMMAND_KEYS = %w[create start stop remove status health logs].freeze

      def self.validate_configuration!(configuration)
        commands = configuration["commands"]
        raise Errors::ConfigurationError, "command manager requires a commands mapping." unless commands.is_a?(Hash)

        validate_keys!(commands)
        validate_actions!(commands)
      end

      def self.validate_keys!(commands)
        unknown = commands.keys - COMMAND_KEYS
        raise Errors::ConfigurationError, "Unknown commands key(s): #{unknown.join(', ')}." unless unknown.empty?
      end

      def self.validate_actions!(commands)
        %w[start stop remove].each { |action| validate_required_command!(commands, action) }
        %w[create status health logs].each { |action| validate_optional_command!(commands, action) }
      end

      def self.validate_required_command!(commands, action)
        command = commands[action]
        return if command.is_a?(String) && !command.empty?

        raise Errors::ConfigurationError, "command manager requires commands.#{action}."
      end

      def self.validate_optional_command!(commands, action)
        command = commands.fetch(action, :missing)
        return if command == :missing || command.is_a?(String)

        raise Errors::ConfigurationError, "commands.#{action} must be a string."
      end

      def create(entry) = !command?("create") || run("create", entry)
      def start(entry) = run("start", entry)
      def stop(entry) = run("stop", entry)

      def remove(entry)
        return false unless stop(entry) && run("remove", entry)

        remove_managed_files(entry)
        true
      end

      def status(entry)
        if command?("status")
          run("status", entry) ? "running" : "stopped"
        else
          "unknown"
        end
      end

      def healthy?(entry)
        return false unless command?("health")

        run("health", entry)
      end

      def logs(entry, *arguments)
        return super unless command?("logs")

        run("logs", entry, arguments)
      end

      def self.directory(entry)
        snapshot = entry.fetch("snapshot")
        File.directory?(snapshot) ? snapshot : entry.fetch("control", snapshot)
      end

      private

      def run(action, entry, arguments = [])
        command = configuration.fetch("commands")[action]
        raise Errors::OperationError, "Missing commands.#{action} for the command manager." unless command

        system(environment(entry), "sh", "-lc", command, "brunch", *arguments, chdir: self.class.directory(entry))
      end

      def command?(action) = configuration.fetch("commands").key?(action)
    end

    module_function

    MANAGER_TYPES = { "docker_compose" => DockerCompose, "podman_compose" => PodmanCompose,
                      "local_process" => LocalProcess, "command" => Command }.freeze

    def build(configuration, manager_types = MANAGER_TYPES)
      manager = configuration.fetch("manager")
      type = manager_types[manager]
      raise Errors::OperationError, "Unknown Brunch manager: #{manager}." unless type

      type.new(configuration)
    end
  end
end
