# frozen_string_literal: true

require "fileutils"
require "open3"
require "socket"
require_relative "errors"
require_relative "reporter"
require_relative "compose_commands"
require_relative "local_process_runtime"
require_relative "managers/port_probe"
require_relative "managers/compose_preparation"
require_relative "managers/published_ports"
require_relative "managers/base"
require_relative "managers/compose_manager"
require_relative "managers/docker_compose"
require_relative "managers/podman_compose"
require_relative "managers/local_process"
require_relative "managers/command"

module Brunch
  module Managers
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
