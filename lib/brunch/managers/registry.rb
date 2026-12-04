# frozen_string_literal: true

module Brunch
  module Managers
    module_function

    MANAGER_TYPES = { "docker_compose" => Compose::Docker, "podman_compose" => Compose::Podman,
                      "local_process" => LocalProcess, "command" => Command }.freeze

    def build(configuration, manager_types = MANAGER_TYPES)
      manager = configuration.fetch("manager")
      type = manager_types[manager]
      raise Brunch::Runtime::Errors::OperationError, "Unknown Brunch manager: #{manager}." unless type

      type.new(configuration)
    end
  end
end
