# frozen_string_literal: true

require_relative "../test_helper"
require "tmpdir"
require_relative "../../lib/brunch"

class CommandInstallerTest < Minitest::Test
  def test_installs_command_without_clobbering_existing_files
    Dir.mktmpdir do |dir|
      previous = ENV.to_h.slice("HOME", "PATH", "BUNDLER_ORIG_PATH")
      ENV["HOME"] = dir
      target = File.join(dir, ".local", "bin")
      ENV["PATH"] = "/usr/bin:/bin"
      ENV["BUNDLER_ORIG_PATH"] = ENV.fetch("PATH", nil)
      installer = Brunch::Git::CommandInstaller.new
      Brunch::Hooks.stub(:external_git_hooks_ext, nil) do
        _out, error = capture_io { installer.install }
        assert_includes error, "Add #{target} to PATH"
      end
      path = File.join(target, "ghe")
      assert File.executable?(path)
      output, status = Open3.capture2(path, "--version")
      assert status.success?
      assert_match(/git-hooks-ext 0\.6\./, output)
      File.write(path, "user command")
      capture_io { installer.install }
      assert_equal "user command", File.read(path)
    ensure
      %w[HOME PATH BUNDLER_ORIG_PATH].each { |key| previous.key?(key) ? ENV[key] = previous[key] : ENV.delete(key) }
    end
  end

  def test_alias_uses_existing_git_hooks_ext
    Dir.mktmpdir do |dir|
      previous = ENV.to_h.slice("HOME", "PATH", "BUNDLER_ORIG_PATH")
      ENV["HOME"] = dir
      target = File.join(dir, ".local", "bin")
      ENV["PATH"] = target
      ENV["BUNDLER_ORIG_PATH"] = ENV.fetch("PATH", nil)
      executable = File.join(dir, "git-hooks-ext")
      File.write(executable, "#!/bin/sh\nprintf '%s\\n' \"$*\"\n")
      File.chmod(0o755, executable)
      Brunch::Hooks.stub(:external_git_hooks_ext, executable) { Brunch::Git::CommandInstaller.new.install }
      output, status = Open3.capture2(File.join(target, "ghe"), "worktree", "list")
      assert status.success?
      assert_equal "worktree list\n", output
    ensure
      %w[HOME PATH BUNDLER_ORIG_PATH].each { |key| previous.key?(key) ? ENV[key] = previous[key] : ENV.delete(key) }
    end
  end

  def test_empty_path_entry_finds_existing_command_in_current_directory
    Dir.mktmpdir do |dir|
      previous = ENV.to_h.slice("PATH", "BUNDLER_ORIG_PATH")
      ENV["BUNDLER_ORIG_PATH"] = ":/nonexistent"
      Dir.chdir(dir) do
        File.write("ghe", "existing")
        File.chmod(0o755, "ghe")
        Brunch::Git::CommandInstaller.new.install
        assert_equal "existing", File.read("ghe")
      end
    ensure
      %w[PATH BUNDLER_ORIG_PATH].each { |key| previous.key?(key) ? ENV[key] = previous[key] : ENV.delete(key) }
    end
  end

  def test_keeps_a_command_already_on_path
    Dir.mktmpdir do |dir|
      previous = ENV.to_h.slice("PATH", "BUNDLER_ORIG_PATH")
      path = File.join(dir, "ghe")
      File.write(path, "existing")
      File.chmod(0o755, path)
      ENV["PATH"] = dir
      ENV["BUNDLER_ORIG_PATH"] = dir
      Brunch::Git::CommandInstaller.new.install
      assert_equal "existing", File.read(path)
    ensure
      %w[PATH BUNDLER_ORIG_PATH].each { |key| previous.key?(key) ? ENV[key] = previous[key] : ENV.delete(key) }
    end
  end
end
