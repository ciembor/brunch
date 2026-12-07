# frozen_string_literal: true

require "fileutils"
require "shellwords"

module Brunch
  module Git
    # Exposes the bundled worktree command without replacing existing commands.
    class CommandInstaller
      # :reek:TooManyStatements
      def install
        return if available?

        directory = File.join(Dir.home, ".local", "bin")
        FileUtils.mkdir_p(directory)
        path = File.join(directory, "ghe")
        write_command(path) unless File.exist?(path) || File.symlink?(path)
        warn "Add #{directory} to PATH to use ghe directly." unless path_directories.include?(directory)
      rescue Errno::EEXIST
        # Another process installed a command after the existence check.
      end

      private

      # :reek:TooManyStatements, :reek:UtilityFunction
      def write_command(path)
        executable = Hooks.send(:external_git_hooks_ext)
        command = executable ? [executable] : [Gem.ruby, Gem.bin_path("git-hooks-ext-rb", "git-hooks-ext")]
        shell_command = command.map { |arg| Shellwords.escape(arg) }.join(" ")
        File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o755) do |file|
          file.write("#!/bin/sh\nexec #{shell_command} \"$@\"\n")
        end
      end

      def available?
        path_directories.any? do |directory|
          path = File.join(directory, "ghe")
          File.file?(path) && File.executable?(path)
        end
      end

      # :reek:UtilityFunction
      def path_directories
        ENV.fetch("BUNDLER_ORIG_PATH") { ENV.fetch("PATH", "") }.split(File::PATH_SEPARATOR).map { |path| File.expand_path(path.empty? ? "." : path) }
      end
    end
  end
end
