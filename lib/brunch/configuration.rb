# frozen_string_literal: true

require "yaml"
require_relative "errors"

module Brunch
  # Loads and validates the project configuration before a manager is built.
  class Configuration
    PORT_RANGE = (1024..49_151)
    CONFIGURATION_KEYS = %w[manager compose_file command commands preferred_port ports].freeze
    COMMAND_KEYS = %w[create start stop remove status health logs].freeze

    def load(root)
      path = File.join(root, "brunch.yml")
      configured = File.file?(path) ? YAML.safe_load_file(path, permitted_classes: [], aliases: false) || {} : {}
      validate_configuration!(configured)
      { "manager" => "docker_compose", "compose_file" => "compose.yaml", "preferred_port" => 3000,
        "ports" => "manual" }.merge(configured)
    rescue Psych::Exception => error
      raise Errors::ConfigurationError, "Invalid brunch.yml: #{error.message}"
    end

    def validate_configuration!(configured)
      raise Errors::ConfigurationError, "brunch.yml must contain a mapping." unless configured.is_a?(Hash)

      unknown = configured.keys - CONFIGURATION_KEYS
      raise Errors::ConfigurationError, "Unknown brunch.yml key(s): #{unknown.join(', ')}." unless unknown.empty?

      value = { "manager" => "docker_compose", "compose_file" => "compose.yaml", "preferred_port" => 3000,
                "ports" => "manual" }.merge(configured)
      unless %w[docker_compose podman_compose local_process command].include?(value["manager"])
        raise Errors::ConfigurationError, "Unknown Brunch manager: #{value['manager']}."
      end
      unless value["preferred_port"].is_a?(Integer) && PORT_RANGE.cover?(value["preferred_port"])
        raise Errors::ConfigurationError, "preferred_port must be a number from #{PORT_RANGE.begin} to #{PORT_RANGE.end}."
      end
      if %w[docker_compose podman_compose].include?(value["manager"]) && (!value["compose_file"].is_a?(String) || value["compose_file"].empty?)
        raise Errors::ConfigurationError, "compose_file must be a non-empty string."
      end
      raise Errors::ConfigurationError, "ports must be manual or auto." unless %w[manual auto].include?(value["ports"])
      if value["ports"] == "auto" && !%w[docker_compose podman_compose].include?(value["manager"])
        raise Errors::ConfigurationError, "ports: auto requires a Docker Compose or Podman Compose manager."
      end
      if value["manager"] == "local_process" && (!value["command"].is_a?(String) || value["command"].empty?)
        raise Errors::ConfigurationError, "local_process manager requires a non-empty command."
      end
      return unless value["manager"] == "command"

      commands = value["commands"]
      raise Errors::ConfigurationError, "command manager requires a commands mapping." unless commands.is_a?(Hash)

      unknown = commands.keys - COMMAND_KEYS
      raise Errors::ConfigurationError, "Unknown commands key(s): #{unknown.join(', ')}." unless unknown.empty?

      %w[start stop remove].each do |action|
        raise Errors::ConfigurationError, "command manager requires commands.#{action}." unless commands[action].is_a?(String) && !commands[action].empty?
      end
      %w[create status health logs].each do |action|
        raise Errors::ConfigurationError, "commands.#{action} must be a string." if commands.key?(action) && !commands[action].is_a?(String)
      end
    end
  end
end
