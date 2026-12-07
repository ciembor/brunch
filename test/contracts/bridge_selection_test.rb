# frozen_string_literal: true

require_relative "../test_helper"
require "tmpdir"
require_relative "../../lib/brunch"

class BridgeSelectionTest < Minitest::Test
  def test_prefers_git_hooks_ext_from_path_and_never_uses_ghe
    Dir.mktmpdir do |dir|
      path = File.join(dir, "git-hooks-ext")
      File.write(path, "#!/bin/sh\necho 'git-hooks-ext 0.6.0'\n")
      File.chmod(0o755, path)
      previous = ENV.fetch("PATH", nil)
      ENV["PATH"] = dir
      assert_equal path, Brunch::Hooks.send(:external_git_hooks_ext)
      File.rename(path, File.join(dir, "ghe"))
      assert_nil Brunch::Hooks.send(:external_git_hooks_ext)
    ensure
      previous ? ENV["PATH"] = previous : ENV.delete("PATH")
    end
  end

  def test_incompatible_and_gem_executables_do_not_hide_a_later_compatible_binary
    Dir.mktmpdir do |dir|
      first = File.join(dir, "first")
      second = File.join(dir, "second")
      FileUtils.mkdir_p([first, second])
      File.write(File.join(first, "git-hooks-ext"), "#!/bin/sh\necho 'git-hooks-ext 0.5.0'\n")
      File.write(File.join(second, "git-hooks-ext"), "#!/bin/sh\necho 'git-hooks-ext 0.6.0'\n")
      [first, second].each { |part| File.chmod(0o755, File.join(part, "git-hooks-ext")) }
      previous = ENV.fetch("PATH", nil)
      ENV["PATH"] = [first, second].join(File::PATH_SEPARATOR)
      assert_equal File.join(second, "git-hooks-ext"), Brunch::Hooks.send(:external_git_hooks_ext)
    ensure
      previous ? ENV["PATH"] = previous : ENV.delete("PATH")
    end
  end

  def test_installer_uses_external_executable_when_available
    calls = []
    Brunch::Hooks.stub(:bridge_installed?, false) do
      Brunch::Hooks.stub(:external_git_hooks_ext, "/opt/bin/git-hooks-ext") do
        Brunch::Hooks.stub(:system, lambda { |*args|
          calls << args
          true
        }) do
          Brunch::Hooks.stub(:configured_bridge_event, "reference-transaction") do
            Brunch::Hooks.send(:install_bridge)
          end
        end
      end
    end
    assert_equal ["/opt/bin/git-hooks-ext", "install"], calls.first
    assert_equal ["git", "config", "--local", "hook.git-hooks-ext.command",
                  "exec /opt/bin/git-hooks-ext reference-transaction"], calls.last
  end

  def test_installer_leaves_existing_bridge_untouched
    Brunch::Hooks.stub(:bridge_installed?, true) do
      Brunch::Hooks.stub(:system, ->(*) { flunk "existing bridge was overwritten" }) do
        assert_nil Brunch::Hooks.send(:install_bridge)
      end
    end
  end

  def test_gem_launchers_and_unusable_programs_are_not_external
    gem_executable = Gem.bin_path("git-hooks-ext-rb", "git-hooks-ext")
    refute Brunch::Hooks.send(:external_executable?, gem_executable)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "git-hooks-ext")
      refute Brunch::Hooks.send(:external_executable?, path)
      ["Gem.activate_bin_path('git-hooks-ext-rb')", "RBENV_ROOT rbenv", "ordinary script"].each_with_index do |body, index|
        File.write(path, "#!/bin/sh\n#{body}\n")
        File.chmod(0o755, path)
        assert_equal index < 2, Brunch::Hooks.send(:ruby_gem_launcher?, path)
      end
      File.write(path, "#!/missing/interpreter\n")
      refute Brunch::Hooks.send(:external_executable?, path)
      File.write(path, "#!/bin/sh\necho unknown\nexit 0\n")
      refute Brunch::Hooks.send(:external_executable?, path)
      File.write(path, "#!/bin/sh\necho 'git-hooks-ext 0.6.0'\nexit 1\n")
      refute Brunch::Hooks.send(:external_executable?, path)
    end
  end

  def test_empty_path_entry_checks_current_directory
    Dir.mktmpdir do |dir|
      previous = ENV.fetch("PATH", nil)
      ENV["PATH"] = ":/nonexistent"
      Dir.chdir(dir) do
        File.write("git-hooks-ext", "#!/bin/sh\necho 'git-hooks-ext 0.6.0'\n")
        File.chmod(0o755, "git-hooks-ext")
        assert_equal File.join(File.realpath(dir), "git-hooks-ext"), Brunch::Hooks.send(:external_git_hooks_ext)
      end
    ensure
      previous ? ENV["PATH"] = previous : ENV.delete("PATH")
    end
  end

  def test_bridge_configuration_read_and_command_validation
    [0, 1, 128].each do |code|
      status = Struct.new(:exitstatus).new(code)
      Open3.stub(:capture2, ["reference-transaction\n", status]) do
        if code == 128
          capture_io { assert_raises(SystemExit) { Brunch::Hooks.send(:bridge_config, "event") } }
        elsif code.zero?
          assert_equal "reference-transaction", Brunch::Hooks.send(:bridge_config, "event")
        else
          assert_nil Brunch::Hooks.send(:bridge_config, "event")
        end
      end
    end
    refute Brunch::Hooks.send(:recognized_bridge_command?, nil)
    refute Brunch::Hooks.send(:recognized_bridge_command?, "'unclosed")
    assert Brunch::Hooks.send(:recognized_bridge_command?, "git-hooks-ext reference-transaction")
    refute Brunch::Hooks.send(:recognized_bridge_command?, "other reference-transaction")
  end

  def test_broken_legacy_symlink_is_never_replaced
    Dir.mktmpdir do |dir|
      path = File.join(dir, "reference-transaction")
      File.symlink("missing", path)
      Brunch::Hooks.stub(:git_output, dir) do
        capture_io { assert_raises(SystemExit) { Brunch::Hooks.send(:bridge_installed?) } }
      end
      assert File.symlink?(path)
    end
  end

  def test_existing_legacy_bridge_is_preserved_and_foreign_hook_rejected
    Dir.mktmpdir do |dir|
      path = File.join(dir, "reference-transaction")
      Brunch::Hooks.stub(:git_output, dir) do
        File.write(path, "#!/bin/sh\n# git-hooks-ext legacy bridge\nexec true\n")
        assert Brunch::Hooks.send(:bridge_installed?)
        File.write(path, "#!/bin/sh\necho custom\n")
        _out, error = capture_io { assert_raises(SystemExit) { Brunch::Hooks.send(:bridge_installed?) } }
        assert_includes error, "Refusing to replace existing hook"
        assert_includes File.read(path), "echo custom"
      end
    end
  end

  def test_existing_config_bridge_is_preserved_and_other_config_rejected
    Brunch::Hooks.stub(:git_output, "/missing/hooks") do
      values = { "event" => "reference-transaction", "command" => "exec /usr/local/bin/git-hooks-ext reference-transaction" }
      Brunch::Hooks.stub(:bridge_config, ->(key) { values[key] }) do
        assert Brunch::Hooks.send(:bridge_installed?)
        values["command"] = "custom command"
        _out, error = capture_io { assert_raises(SystemExit) { Brunch::Hooks.send(:bridge_installed?) } }
        assert_includes error, "Refusing to replace"
        values.clear
        refute Brunch::Hooks.send(:bridge_installed?)
      end
    end
  end
end
