# frozen_string_literal: true

module Brunch
  module Managers
    # Runs project-provided commands, making Brunch compatible with tools such
    # as Podman, Kubernetes wrappers, Foreman, or custom process supervisors.
    class Command < Base
      COMMAND_KEYS = %w[create start stop remove status health logs].freeze

      def self.validate_configuration!(configuration)
        commands = configuration["commands"]
        raise Brunch::Runtime::Errors::ConfigurationError, "command manager requires a commands mapping." unless commands.is_a?(Hash)

        validate_keys!(commands)
        validate_actions!(commands)
      end

      def self.validate_keys!(commands)
        unknown = commands.keys - COMMAND_KEYS
        raise Brunch::Runtime::Errors::ConfigurationError, "Unknown commands key(s): #{unknown.join(', ')}." unless unknown.empty?
      end

      def self.validate_actions!(commands)
        %w[start stop remove].each { |action| validate_required_command!(commands, action) }
        %w[create status health logs].each { |action| validate_optional_command!(commands, action) }
      end

      def self.validate_required_command!(commands, action)
        command = commands[action]
        return if command.is_a?(String) && !command.empty?

        raise Brunch::Runtime::Errors::ConfigurationError, "command manager requires commands.#{action}."
      end

      def self.validate_optional_command!(commands, action)
        command = commands.fetch(action, :missing)
        return if command == :missing || command.is_a?(String)

        raise Brunch::Runtime::Errors::ConfigurationError, "commands.#{action} must be a string."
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
        raise Brunch::Runtime::Errors::OperationError, "Missing commands.#{action} for the command manager." unless command

        system(environment(entry), "sh", "-lc", command, "brunch", *arguments, chdir: self.class.directory(entry))
      end

      def command?(action) = configuration.fetch("commands").key?(action)
    end
  end
end
