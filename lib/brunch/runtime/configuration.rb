# frozen_string_literal: true

require "yaml"
require "json"

module Brunch
  module Runtime
    # Loads and validates the project configuration before a manager is built.
    class Configuration
      PORT_RANGE = (1024..49_151)
      CONFIGURATION_KEYS = %w[manager compose_file command commands preferred_port ports].freeze
      COMMAND_KEYS = Managers::Command::COMMAND_KEYS
      DEFAULTS = { "manager" => "docker_compose", "compose_file" => "compose.yaml", "preferred_port" => 3000,
                   "ports" => "manual" }.freeze

      def initialize(manager_types: Managers::MANAGER_TYPES)
        @manager_types = manager_types
      end

      def load(root)
        configured = self.class.read_configuration(root)
        validate_configuration!(configured)
        JSON.parse(JSON.generate(DEFAULTS.merge(configured)), freeze: true)
      rescue Psych::Exception => error
        raise Brunch::Runtime::Errors::ConfigurationError, "Invalid brunch.yml: #{error.message}"
      end

      def self.read_configuration(root)
        path = File.join(root, "brunch.yml")
        return {} unless File.file?(path)

        value = YAML.safe_load_file(path, permitted_classes: [], aliases: false)
        value.nil? ? {} : value
      end

      def validate_configuration!(configured)
        raise Brunch::Runtime::Errors::ConfigurationError, "brunch.yml must contain a mapping." unless configured.is_a?(Hash)

        manager = manager_type!(configured.fetch("manager", DEFAULTS.fetch("manager")))
        validate_keys!(configured, CONFIGURATION_KEYS + manager.configuration_keys, "brunch.yml")
        value = DEFAULTS.merge(configured)
        validate_values!(value, manager)
      end

      def validate_values!(value, manager)
        validate_port!(value)
        validate_ports!(value["ports"], manager)
        manager.validate_configuration!(value)
      end

      def validate_keys!(value, allowed, label)
        unknown = value.keys - allowed
        self.class.raise_unknown_keys!(unknown, label)
      end

      def self.raise_unknown_keys!(unknown, label)
        return if unknown.empty?

        raise Brunch::Runtime::Errors::ConfigurationError, "Unknown #{label} key(s): #{unknown.join(', ')}."
      end

      def manager_type!(name)
        type = @manager_types[name]
        return type if type

        raise Brunch::Runtime::Errors::ConfigurationError, "Unknown Brunch manager: #{name}."
      end

      def validate_port!(value)
        port = value["preferred_port"]
        return if port.is_a?(Integer) && PORT_RANGE.cover?(port)

        raise Brunch::Runtime::Errors::ConfigurationError, "preferred_port must be a number from #{PORT_RANGE.begin} to #{PORT_RANGE.end}."
      end

      def validate_ports!(ports, manager)
        raise Brunch::Runtime::Errors::ConfigurationError, "ports must be manual or auto." unless %w[manual auto].include?(ports)
        return unless ports == "auto" && !manager.supports_auto_ports?

        raise Brunch::Runtime::Errors::ConfigurationError, "ports: auto requires a Docker Compose or Podman Compose manager."
      end

      private :validate_values!, :validate_keys!, :manager_type!, :validate_port!, :validate_ports!
    end
  end
end
