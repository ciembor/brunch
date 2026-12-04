# frozen_string_literal: true

require "yaml"
require_relative "errors"

module Brunch
  # Loads and validates the project configuration before a manager is built.
  class Configuration
    PORT_RANGE = (1024..49_151)
    CONFIGURATION_KEYS = %w[manager compose_file command commands preferred_port ports].freeze
    COMMAND_KEYS = %w[create start stop remove status health logs].freeze
    DEFAULTS = { "manager" => "docker_compose", "compose_file" => "compose.yaml", "preferred_port" => 3000,
                 "ports" => "manual" }.freeze

    def load(root)
      configured = self.class.read_configuration(root)
      validate_configuration!(configured)
      DEFAULTS.merge(configured)
    rescue Psych::Exception => error
      raise Errors::ConfigurationError, "Invalid brunch.yml: #{error.message}"
    end

    def self.read_configuration(root)
      path = File.join(root, "brunch.yml")
      File.file?(path) ? YAML.safe_load_file(path, permitted_classes: [], aliases: false) || {} : {}
    end

    def validate_configuration!(configured)
      raise Errors::ConfigurationError, "brunch.yml must contain a mapping." unless configured.is_a?(Hash)

      validate_keys!(configured, CONFIGURATION_KEYS, "brunch.yml")
      value = DEFAULTS.merge(configured)
      validate_values!(value)
    end

    def validate_values!(value)
      validate_manager!(value)
      validate_port!(value)
      validate_compose!(value)
      validate_command!(value)
    end

    def validate_keys!(value, allowed, label)
      unknown = value.keys - allowed
      self.class.raise_unknown_keys!(unknown, label)
    end

    def self.raise_unknown_keys!(unknown, label)
      return if unknown.empty?

      raise Errors::ConfigurationError, "Unknown #{label} key(s): #{unknown.join(', ')}."
    end

    def validate_manager!(value)
      manager = value["manager"]
      return if %w[docker_compose podman_compose local_process command].include?(manager)

      raise Errors::ConfigurationError, "Unknown Brunch manager: #{manager}."
    end

    def validate_port!(value)
      port = value["preferred_port"]
      return if port.is_a?(Integer) && PORT_RANGE.cover?(port)

      raise Errors::ConfigurationError, "preferred_port must be a number from #{PORT_RANGE.begin} to #{PORT_RANGE.end}."
    end

    def validate_compose!(value)
      manager, compose_file, ports = value.values_at("manager", "compose_file", "ports")
      compose = %w[docker_compose podman_compose].include?(manager)
      raise Errors::ConfigurationError, "compose_file must be a non-empty string." if compose && (!compose_file.is_a?(String) || compose_file.empty?)

      validate_ports!(ports, compose)
    end

    def validate_ports!(ports, compose)
      raise Errors::ConfigurationError, "ports must be manual or auto." unless %w[manual auto].include?(ports)
      raise Errors::ConfigurationError, "ports: auto requires a Docker Compose or Podman Compose manager." if ports == "auto" && !compose
    end

    def validate_command!(value)
      manager, command, commands = value.values_at("manager", "command", "commands")
      validate_local_process!(command) if manager == "local_process"
      validate_commands!(commands) if manager == "command"
    end

    def validate_local_process!(command)
      return if self.class.valid_command?(command)

      raise Errors::ConfigurationError, "local_process manager requires a non-empty command."
    end

    def validate_commands!(commands)
      raise Errors::ConfigurationError, "command manager requires a commands mapping." unless commands.is_a?(Hash)

      validate_keys!(commands, COMMAND_KEYS, "commands")
      validate_command_actions!(commands)
    end

    def validate_command_actions!(commands)
      %w[start stop remove].each { |action| validate_required_command!(commands, action) }
      %w[create status health logs].each { |action| validate_optional_command!(commands, action) }
    end

    def validate_required_command!(commands, action)
      command = commands[action]
      return if self.class.valid_command?(command)

      raise Errors::ConfigurationError, "command manager requires commands.#{action}."
    end

    def validate_optional_command!(commands, action)
      command = commands.fetch(action, :missing)
      case command
      when :missing, String then return
      end

      raise Errors::ConfigurationError, "commands.#{action} must be a string."
    end

    def self.valid_command?(command)
      command.is_a?(String) && !command.empty?
    end
  end
end
