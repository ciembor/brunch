# frozen_string_literal: true

module Brunch
  module Managers
    module Compose
      module Commands
        # Resolves paths used by Compose command lines.
        class Base
          def initialize(entry)
            @entry = entry
          end

          def project = @entry.fetch("project")
          def source = @entry.fetch("snapshot")
          def compose_file = @entry.fetch("compose_file")
          def source_file = File.join(source, compose_file)

          def directory
            File.file?(source_file) ? source : @entry.fetch("control", source)
          end

          def rendered_file = @entry.fetch("rendered_compose", File.join(directory, compose_file))

          def options = {}
          def source_options = {}
        end
      end
    end
  end
end
