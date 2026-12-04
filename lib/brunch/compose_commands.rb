# frozen_string_literal: true

module Brunch
  module ComposeCommands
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

    # Builds Docker Compose invocations.
    class Docker < Base
      def command(*arguments)
        ["docker", "compose", "--project-name", project, "--project-directory", directory, "--file", rendered_file,
         *arguments]
      end

      def source_command(*arguments)
        ["docker", "compose", "--project-name", project, "--project-directory", source, "--file", source_file,
         *arguments]
      end
    end

    # Builds Podman Compose invocations and runs them in the project directory.
    class Podman < Base
      def command(*arguments) = ["podman", "compose", "-p", project, "-f", rendered_file, *arguments]
      def source_command(*arguments) = ["podman", "compose", "-p", project, "-f", source_file, *arguments]
      def options = { chdir: directory }
      def source_options = { chdir: source }
    end
  end
end
