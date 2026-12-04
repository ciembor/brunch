# frozen_string_literal: true

module Brunch
  module Managers
    module Compose
      # Copies the Compose file into a managed control directory when needed.
      class Preparation
        def initialize(entry, auto_ports)
          @entry = entry
          @auto_ports = auto_ports
        end

        def prepare
          source = source_file
          raise Brunch::Runtime::Errors::OperationError, "Missing #{@entry.fetch('compose_file')} in #{@entry.fetch('snapshot')}." unless File.file?(source)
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
    end
  end
end
