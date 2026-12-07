# frozen_string_literal: true

require "fileutils"
require "open3"
require "shellwords"

module Brunch
  module Git
    module Hooks
      # Hook scripts are separate entry points; abort preserves their failure status for Git.
      EVENTS = %w[branch-created branch-deleted remote-branch-created remote-branch-updated post-checkout worktree-created
                  worktree-removed worktree-moved worktree-pruned worktree-repaired].freeze

      module_function

      def install
        install_bridge

        install_events(git_output("rev-parse", "--git-path", "hooks"))
        CommandInstaller.new.install
        puts "Brunch hooks are installed."
      end

      # :reek:TooManyStatements
      def install_bridge
        return if bridge_installed?

        executable = external_git_hooks_ext
        command = executable ? [executable] : [Gem.ruby, Gem.bin_path("git-hooks-ext-rb", "git-hooks-ext")]
        abort "Could not install the git-hooks-ext bridge." unless system(*command, "install")

        configure_bridge(executable || command.last)
      end
      private_class_method :install_bridge

      def external_git_hooks_ext
        ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).each do |directory|
          executable = File.expand_path("git-hooks-ext", directory.empty? ? "." : directory)
          return executable if external_executable?(executable)
        end
        nil
      end
      private_class_method :external_git_hooks_ext

      # :reek:TooManyStatements
      def external_executable?(path)
        return false unless File.file?(path) && File.executable?(path)
        return false if File.realpath(path) == File.realpath(Gem.bin_path("git-hooks-ext-rb", "git-hooks-ext"))
        return false if ruby_gem_launcher?(path)

        version, status = Open3.capture2(path, "--version", err: File::NULL)
        match = version.match(/\Agit-hooks-ext (\d+\.\d+\.\d+)/)
        status.success? && match && Gem::Version.new(match[1]) >= Gem::Version.new("0.6.0")
      rescue SystemCallError
        false
      end
      private_class_method :external_executable?

      def ruby_gem_launcher?(path)
        contents = File.binread(path, 4096)
        (contents.include?("git-hooks-ext-rb") && contents.include?("Gem.")) ||
          (contents.include?("RBENV_ROOT") && contents.include?("rbenv"))
      end
      private_class_method :ruby_gem_launcher?

      # :reek:TooManyStatements
      def bridge_installed?
        hooks_path = git_output("rev-parse", "--git-path", "hooks")
        path = File.join(hooks_path, "reference-transaction")
        return legacy_bridge?(path) if File.exist?(path) || File.symlink?(path)

        event = bridge_config("event")
        command = bridge_config("command")
        return false unless event || command
        return true if event == "reference-transaction" && recognized_bridge_command?(command)

        abort "Refusing to replace existing git-hooks-ext bridge configuration."
      end
      private_class_method :bridge_installed?

      def legacy_bridge?(path)
        marker = if File.file?(path)
                   File.open(path) do |file|
                     file.each_line.take(2).last
                   end
                 end
        abort "Refusing to replace existing hook: #{path}" unless marker == "# git-hooks-ext legacy bridge\n"

        true
      end
      private_class_method :legacy_bridge?

      def bridge_config(field)
        output, status = Open3.capture2("git", "config", "--get", "hook.git-hooks-ext.#{field}")
        code = status.exitstatus
        abort "Could not inspect the git-hooks-ext bridge." unless [0, 1].include?(code)

        code.zero? ? output.chomp : nil
      end
      private_class_method :bridge_config

      # :reek:DuplicateMethodCall
      def recognized_bridge_command?(command)
        return false unless command

        args = Shellwords.split(command)
        args.shift if args[0] == "exec"
        args.length == 2 && %w[git-hooks-ext ghe].include?(File.basename(args[0])) && args[1] == "reference-transaction"
      rescue ArgumentError
        false
      end
      private_class_method :recognized_bridge_command?

      def configure_bridge(executable)
        return unless configured_bridge_event == "reference-transaction"

        command = "exec #{Shellwords.escape(executable)} reference-transaction"
        return if system("git", "config", "--local", "hook.git-hooks-ext.command", command)

        abort "Could not configure the git-hooks-ext bridge."
      end
      private_class_method :configure_bridge

      def configured_bridge_event
        event, status = Open3.capture2("git", "config", "--local", "--get", "hook.git-hooks-ext.event")
        code = status.exitstatus
        abort "Could not inspect the git-hooks-ext bridge." unless [0, 1].include?(code)

        code.zero? ? event.chomp : nil
      end
      private_class_method :configured_bridge_event

      def install_events(hooks_dir)
        EVENTS.each { |event| install_hook(File.join(hooks_dir, event), event) }
      end

      def dispatch(event, arguments)
        case event
        when "post-checkout"
          CLI.start(["activate"]) if arguments.fetch(2, "0") == "1"
        when "branch-created", "remote-branch-created", "remote-branch-updated"
          register_branch(arguments)
        when "branch-deleted"
          dispatch_branch_deletion(arguments)
        when "worktree-created", "worktree-removed", "worktree-moved", "worktree-pruned", "worktree-repaired"
          dispatch_worktree_event(event, arguments)
        else
          abort "Unknown hook event: #{event}"
        end
      end

      def dispatch_branch_deletion(arguments)
        with_branch_deletion_hook do
          CLI.start(["branch-deleted", arguments.fetch(0), arguments.fetch(2)])
        end
      end

      def register_branch(arguments)
        CLI.start(["register", arguments.fetch(0)])
      end

      def dispatch_worktree_event(event, arguments)
        CLI.start(["worktree-event", event, *arguments])
      end

      def git_output(*arguments)
        output, status = Open3.capture2("git", *arguments)
        abort "Git command failed: git #{arguments.join(' ')}" unless status.success?

        output.strip
      end
      private_class_method :git_output

      def with_branch_deletion_hook
        previous = ENV.fetch("BRUNCH_BRANCH_DELETION_HOOK", nil)
        ENV["BRUNCH_BRANCH_DELETION_HOOK"] = "1"
        yield
      ensure
        previous ? ENV["BRUNCH_BRANCH_DELETION_HOOK"] = previous : ENV.delete("BRUNCH_BRANCH_DELETION_HOOK")
      end
      private_class_method :with_branch_deletion_hook

      def install_hook(path, event)
        contents = hook_contents(event)
        abort "Refusing to replace existing hook: #{path}" if File.exist?(path) && File.read(path) != contents && !brunch_hook?(path)

        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, contents)
        FileUtils.chmod(0o755, path)
      end
      private_class_method :install_hook

      def brunch_hook?(path)
        contents = File.read(path)
        contents.include?("require \"brunch\"") && contents.include?("Brunch::Hooks.dispatch")
      end
      private_class_method :brunch_hook?

      def hook_contents(event)
        library_path = File.expand_path("../../brunch.rb", __dir__)
        <<~RUBY
          #!#{Gem.ruby}
          # frozen_string_literal: true

          repo_root = `git rev-parse --show-toplevel`.strip
          gemfile = File.join(repo_root, "Gemfile")
          bundled = false
          if File.file?(gemfile) && File.read(gemfile).match?(/gem[[:space:]]+["']brunch["']/)
            ENV["BUNDLE_GEMFILE"] = gemfile
            begin
              require "bundler/setup"
              bundled = true
            rescue LoadError, StandardError
              ENV.delete("BUNDLE_GEMFILE")
            end
          end

          if !bundled && File.file?(gemfile)
            require #{library_path.inspect}
          else
            require "brunch"
          end
          Brunch::Hooks.dispatch(#{event.inspect}, ARGV)
        RUBY
      end
      private_class_method :hook_contents
    end
  end
end
