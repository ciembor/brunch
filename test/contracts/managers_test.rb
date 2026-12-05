# frozen_string_literal: true

require_relative "../test_helper"
require "tmpdir"
require "socket"
require_relative "../../lib/brunch"

class ManagersContractTest < Minitest::Test
  def with_entry
    Dir.mktmpdir("brunch-manager-test") do |directory|
      raise "Could not initialize test repository" unless system("git", "init", "-q", directory, out: File::NULL)

      snapshot = File.join(directory, "snapshot")
      control = File.join(directory, ".git", "brunch", "controls", "brunch-topic")
      FileUtils.mkdir_p([snapshot, control])
      entry = { "ref" => "topic", "port" => 31_234, "project" => "brunch-topic",
                "snapshot" => snapshot, "control" => control, "compose_file" => "compose.yaml" }
      yield entry
    end
  end

  def test_base_environment_port_probe_and_safe_cleanup
    with_entry do |entry|
      manager = Brunch::Managers::Base.new({})
      assert_equal({ "BRUNCH_REF" => "topic", "BRUNCH_PORT" => "31234", "BRUNCH_PROJECT" => "brunch-topic",
                     "BRUNCH_SNAPSHOT" => entry.fetch("snapshot") }, manager.environment(entry))
      assert manager.create(entry)
      assert_raises(NotImplementedError) { manager.start(entry) }
      assert_raises(NotImplementedError) { manager.stop(entry) }
      manager.define_singleton_method(:start) { |_entry| :started }
      manager.define_singleton_method(:stop) { |_entry| true }
      assert_equal :started, manager.resume(entry)
      assert_equal "unknown", manager.status(entry)
      refute manager.healthy?(entry)
      _out, err = capture_io { refute manager.logs(entry) }
      assert_includes err, "not supported"

      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      refute manager.port_available?(port)
      server.close
      assert manager.port_available?(port)

      assert manager.remove(entry.merge("source_type" => "worktree"))
      refute_path_exists entry.fetch("control")
      assert_path_exists entry.fetch("snapshot")
      assert manager.reset(entry)
      assert_path_exists entry.fetch("snapshot")
    ensure
      server&.close unless server&.closed?
    end
  end

  def test_compose_commands_and_health_cover_both_engines
    with_entry do |entry|
      File.write(File.join(entry.fetch("snapshot"), "compose.yaml"), "services: {}\n")
      [Brunch::Managers::DockerCompose, Brunch::Managers::PodmanCompose].each do |klass|
        manager = klass.new({})
        calls = []
        manager.define_singleton_method(:system) do |*args, **kwargs|
          calls << [args, kwargs]
          true
        end
        assert manager.available?
        assert manager.start(entry)
        success = Struct.new(:success?).new(true)
        manager.define_singleton_method(:sleep) { |_seconds| nil }
        Open3.stub(:capture2, ["container-id\n", success]) { assert manager.resume(entry) }
        assert(calls.any? { |args, _| args.last == "start" })
        Open3.stub(:capture2, ["", success]) { refute manager.resume(entry) }
        assert manager.logs(entry)
        assert manager.logs(entry, "--follow", "web")
        assert manager.stop(entry)
        command = manager.class.compose_commands(entry).command("ps")
        assert_includes command, entry.fetch("project")
        assert_includes command, File.join(entry.fetch("snapshot"), "compose.yaml")
        assert(calls.any? { |args, _| args.include?("--tail") })
        assert(calls.any? { |args, _| args.include?("--follow") })

        Open3.stub(:capture2, ["container-id\n", success]) do
          assert manager.healthy?(entry)
          assert_equal "running", manager.status(entry)
        end
        Open3.stub(:capture2, ["", success]) do
          refute manager.healthy?(entry)
          assert_equal "stopped", manager.status(entry)
        end
        failure = Struct.new(:success?).new(false)
        Open3.stub(:capture2, ["", failure]) do
          refute manager.healthy?(entry)
          assert_equal "unknown", manager.status(entry)
        end
        manager.define_singleton_method(:available?) { false }
        assert_equal "unavailable", manager.status(entry)
        refute manager.healthy?(entry)
        refute manager.remove(entry)
      end
    end
  end

  def test_compose_renders_source_configuration_for_both_engines
    with_entry do |entry|
      File.write(File.join(entry.fetch("snapshot"), "compose.yaml"), "services: {}\n")
      success = Struct.new(:success?).new(true)
      failure = Struct.new(:success?).new(false)
      [Brunch::Managers::DockerCompose, Brunch::Managers::PodmanCompose].each do |klass|
        manager = klass.new({})
        captured = []
        Open3.stub(:capture3, lambda { |*arguments, **options|
          captured << [arguments, options]
          ["services: {}\n", "", success]
        }) do
          assert_equal ["services: {}\n", nil], manager.render_compose(entry)
        end
        assert_includes captured.first.first, File.join(entry.fetch("snapshot"), "compose.yaml")
        assert_equal(entry.fetch("snapshot"), captured.first.last[:chdir]) if klass == Brunch::Managers::PodmanCompose
        Open3.stub(:capture3, ["", "invalid compose", failure]) do
          assert_equal [nil, "invalid compose"], manager.render_compose(entry)
        end
      end
    end
  end

  def test_compose_preparation_keeps_source_file_private_when_auto_ports_are_enabled
    with_entry do |entry|
      source = File.join(entry.fetch("snapshot"), "compose.yaml")
      File.write(source, "services: {}\n")
      manager = Brunch::Managers::DockerCompose.new({})

      assert manager.prepare_environment(entry, auto_ports: true)
      refute_path_exists File.join(entry.fetch("control"), "compose.yaml")
      assert_equal "services: {}\n", File.read(source)
    end
  end

  def test_podman_uses_control_directory_after_worktree_source_is_removed
    with_entry do |entry|
      manager = Brunch::Managers::PodmanCompose.new({})
      FileUtils.rm_rf(entry.fetch("snapshot"))
      calls = []
      manager.define_singleton_method(:system) do |*_arguments, **options|
        calls << options
        true
      end
      assert manager.stop(entry.merge("source_type" => "worktree"))
      assert_equal entry.fetch("control"), calls.last.fetch(:chdir)
    end
  end

  def test_compose_port_probe_fallback_and_resource_removal
    with_entry do |entry|
      manager = Brunch::Managers::DockerCompose.new({})
      manager.define_singleton_method(:available?) { true }
      manager.define_singleton_method(:compose) { |*_arguments| true }
      occupied = TCPServer.new("127.0.0.1", 0)
      port = occupied.addr[1]
      Open3.stub(:capture2, ["127.0.0.1:#{port}->3000/tcp", nil]) do
        refute manager.port_available?(port)
      end
      Open3.stub(:capture2, ["", nil]) { refute manager.port_available?(port) }
      occupied.close
      Open3.stub(:capture2, ["", nil]) { assert manager.port_available?(port) }
      assert manager.remove(entry.merge("source_type" => "worktree"))
      refute_path_exists entry.fetch("control")
    ensure
      occupied&.close unless occupied&.closed?
    end
  end

  def test_port_probe_uses_requested_protocol_and_bind_address
    base = Brunch::Managers::Base.new({})
    udp = UDPSocket.new
    udp.bind("127.0.0.1", 0)
    port = udp.addr[1]
    refute base.port_available?(port, protocol: "udp", host_ip: "127.0.0.1")
    refute base.port_available?(port, protocol: "udp", host_ip: "0.0.0.0")
    assert base.port_available?(port, protocol: "tcp", host_ip: "127.0.0.1")
    udp.close
    assert base.port_available?(port, protocol: "udp", host_ip: "127.0.0.1")
    Socket.stub(:new, lambda { |family, *_arguments|
      assert_equal Socket::AF_INET6, family
      raise Errno::EAFNOSUPPORT
    }) do
      refute base.port_available?(port, protocol: "udp", host_ip: "::1")
    end
  ensure
    udp&.close unless udp&.closed?
  end

  def test_compose_port_probe_matches_protocol_and_host_address
    manager = Brunch::Managers::DockerCompose.new({})
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    server.close
    published = "127.0.0.1:#{port}->80/udp, :::#{port}->80/tcp"
    Open3.stub(:capture2, [published, nil]) do
      refute manager.port_available?(port, protocol: "udp", host_ip: "127.0.0.1")
      refute manager.port_available?(port, protocol: "tcp", host_ip: "127.0.0.1")
    end
    Open3.stub(:capture2, ["127.0.0.1:#{port}->80/udp", nil]) do
      assert manager.port_available?(port, protocol: "tcp", host_ip: "127.0.0.1")
    end
    refute Brunch::Managers::PublishedPorts.new(port, "tcp", "127.0.0.2").host_ip_conflict?("127.0.0.1")
    assert Brunch::Managers::PublishedPorts.new(port, "tcp", "127.0.0.2").host_ip_conflict?("0.0.0.0")
    assert Brunch::Managers::PublishedPorts.new(port, "tcp", "0.0.0.0").host_ip_conflict?("127.0.0.1")
    assert Brunch::Managers::PublishedPorts.new(port, "tcp", "::").host_ip_conflict?("::1")
  ensure
    server&.close unless server&.closed?
  end

  def test_compose_resume_reports_start_failure
    with_entry do |entry|
      manager = Brunch::Managers::DockerCompose.new({})
      manager.define_singleton_method(:compose) { |*_arguments| false }
      refute manager.resume(entry)
    end
  end

  def test_podman_health_checks_running_containers_by_project_label
    with_entry do |entry|
      manager = Brunch::Managers::PodmanCompose.new({})
      manager.define_singleton_method(:available?) { true }
      success = Struct.new(:success?).new(true)
      expected = ["podman", "ps", "--filter", "label=com.docker.compose.project=brunch-topic", "--quiet"]
      Open3.stub(:capture2, lambda { |*command|
        assert_equal expected, command
        ["container-id\n", success]
      }) do
        assert manager.healthy?(entry)
      end
    end
  end

  def test_compose_reset_preserves_snapshot_and_factory_builds_each_engine
    with_entry do |entry|
      assert_instance_of Brunch::Managers::DockerCompose, Brunch::Managers.build("manager" => "docker_compose")
      assert_instance_of Brunch::Managers::PodmanCompose, Brunch::Managers.build("manager" => "podman_compose")
      manager = Brunch::Managers::DockerCompose.new({})
      calls = []
      manager.define_singleton_method(:available?) { true }
      manager.define_singleton_method(:compose) do |*arguments|
        calls << arguments
        true
      end
      assert manager.reset(entry)
      assert_equal [entry, "down", "--remove-orphans"], calls.last
      assert_path_exists entry.fetch("snapshot")
    end
  end

  def test_manager_cleanup_without_control_and_unavailable_compose_paths
    with_entry do |entry|
      base = Brunch::Managers::Base.new({})
      base.remove_managed_files(entry.merge("source_type" => "worktree", "control" => nil))
      assert_path_exists entry.fetch("snapshot")

      docker = Brunch::Managers::DockerCompose.new({})
      docker.define_singleton_method(:available?) { false }
      refute docker.stop(entry)
      refute docker.reset(entry)
      assert_path_exists entry.fetch("snapshot")
      assert_equal entry.fetch("control"), docker.class.compose_commands(entry).directory
      [Brunch::Managers::DockerCompose, Brunch::Managers::PodmanCompose].each do |klass|
        manager = klass.new({})
        manager.define_singleton_method(:available?) { false }
        worktree_entry = entry.merge("source_type" => "worktree")
        refute manager.stop(worktree_entry)
        refute manager.reset(worktree_entry)
        refute manager.remove(worktree_entry)
        assert_path_exists entry.fetch("control")
      end
    end
  end

  def test_worktree_cleanup_rejects_corrupt_control_paths
    with_entry do |entry|
      base = Brunch::Managers::Base.new({})
      snapshot = entry.fetch("snapshot")
      control = entry.fetch("control")
      outside = File.join(File.dirname(snapshot), "user-data")
      FileUtils.mkdir_p(outside)
      File.write(File.join(outside, "keep"), "safe")
      [snapshot, outside, File.join(control, "..", "..", "..", "..", "user-data")].each do |target|
        assert_raises(Brunch::Errors::OperationError) do
          base.remove_managed_files(entry.merge("source_type" => "worktree", "control" => target))
        end
        assert_path_exists File.join(outside, "keep")
        assert_path_exists snapshot
      end
      FileUtils.rm_rf(control)
      File.symlink(outside, control)
      assert_raises(Brunch::Errors::OperationError) do
        base.remove_managed_files(entry.merge("source_type" => "worktree"))
      end
      assert_path_exists File.join(outside, "keep")
    end
  end

  def test_worktree_cleanup_rejects_a_fake_control_root
    with_entry do |entry|
      Dir.mktmpdir("fake-brunch-root") do |outside|
        fake_control = File.join(outside, "brunch", "controls", entry.fetch("project"))
        FileUtils.mkdir_p(fake_control)
        File.write(File.join(fake_control, "keep"), "safe")

        assert_raises(Brunch::Errors::OperationError) do
          Brunch::Managers::Base.remove_managed_files(entry.merge("source_type" => "worktree", "control" => fake_control))
        end
        assert_path_exists File.join(fake_control, "keep")
      end
    end
  end

  def test_cleanup_never_removes_git_worktree_when_source_type_is_missing
    with_entry do |entry|
      snapshot = entry.fetch("snapshot")
      File.write(File.join(snapshot, ".git"), "gitdir: elsewhere")
      Brunch::Managers::Base.remove_managed_files(entry.except("source_type", "control"))
      assert_path_exists snapshot
      assert_path_exists File.join(snapshot, ".git")
      File.delete(File.join(snapshot, ".git"))
      File.symlink("missing-git-dir", File.join(snapshot, ".git"))
      Brunch::Managers::Base.remove_managed_files(entry.except("source_type", "control"))
      assert_path_exists snapshot
    end
  end

  def test_cleanup_preserves_plain_snapshot_when_source_type_is_missing
    with_entry do |entry|
      snapshot = entry.fetch("snapshot")
      File.write(File.join(snapshot, "keep"), "safe")

      Brunch::Managers::Base.remove_managed_files(entry.except("source_type", "control"))

      assert_path_exists File.join(snapshot, "keep")
    end
  end

  def test_cleanup_rejects_worktree_marker_inside_managed_control
    with_entry do |entry|
      File.write(File.join(entry.fetch("control"), ".git"), "gitdir: elsewhere")

      assert_raises(Brunch::Errors::OperationError) do
        Brunch::Managers::Base.remove_managed_files(entry.merge("source_type" => "worktree"))
      end
      assert_path_exists entry.fetch("control")
    end
  end

  def test_base_cleanup_requires_successful_stop
    with_entry do |entry|
      manager = Brunch::Managers::Base.new({})
      calls = []
      stop_succeeds = false
      manager.define_singleton_method(:stop) do |_current|
        calls << :stop
        stop_succeeds
      end
      manager.define_singleton_method(:remove_managed_files) do |_current|
        calls << :files
      end

      refute manager.reset(entry)
      refute manager.remove(entry)
      assert_equal %i[stop stop], calls
      assert_path_exists entry.fetch("snapshot")

      stop_succeeds = true
      assert manager.reset(entry)
      assert manager.remove(entry)
      assert_equal %i[stop stop stop files stop files], calls
    end
  end

  def test_compose_failed_down_preserves_files_and_success_uses_expected_volume_flags
    with_entry do |entry|
      [Brunch::Managers::DockerCompose, Brunch::Managers::PodmanCompose].each do |klass|
        manager = klass.new({})
        calls = []
        compose_succeeds = false
        manager.define_singleton_method(:available?) { true }
        manager.define_singleton_method(:compose) do |_current, *arguments|
          calls << arguments
          compose_succeeds
        end
        refute manager.reset(entry)
        refute manager.remove(entry)
        assert_equal [["down", "--remove-orphans"], ["down", "--volumes", "--remove-orphans"]], calls
        assert_path_exists entry.fetch("snapshot")

        compose_succeeds = true
        assert manager.reset(entry)
        assert_path_exists entry.fetch("snapshot")
        assert_equal ["down", "--remove-orphans"], calls.last
        FileUtils.mkdir_p(entry.fetch("snapshot"))
        assert manager.remove(entry)
        assert_path_exists entry.fetch("snapshot")
        assert_equal ["down", "--volumes", "--remove-orphans"], calls.last
        FileUtils.mkdir_p(entry.fetch("snapshot"))
      end
    end
  end

  def test_cleanup_propagates_stop_and_down_errors_without_removing_files
    with_entry do |entry|
      base = Brunch::Managers::Base.new({})
      base.define_singleton_method(:stop) { |_current| raise IOError, "stop failed" }
      assert_raises(IOError) { base.reset(entry) }
      assert_raises(IOError) { base.remove(entry) }
      assert_path_exists entry.fetch("snapshot")

      [Brunch::Managers::DockerCompose, Brunch::Managers::PodmanCompose].each do |klass|
        manager = klass.new({})
        manager.define_singleton_method(:available?) { true }
        manager.define_singleton_method(:compose) { |*_arguments| raise IOError, "down failed" }
        assert_raises(IOError) { manager.reset(entry) }
        assert_raises(IOError) { manager.remove(entry) }
        assert_path_exists entry.fetch("snapshot")
      end
    end
  end

  def test_command_remove_stops_before_removing_and_preserves_files_on_failure
    with_entry do |entry|
      events = File.join(entry.fetch("snapshot"), "events")
      commands = { "stop" => "printf 'stop\\n' >> events; false", "remove" => "printf 'remove\\n' >> events" }
      manager = Brunch::Managers::Command.new("commands" => commands)
      refute manager.remove(entry)
      assert_equal "stop\n", File.read(events)
      assert_path_exists entry.fetch("snapshot")

      commands = { "stop" => "printf 'stop\\n' >> events", "remove" => "printf 'remove\\n' >> events; false" }
      manager = Brunch::Managers::Command.new("commands" => commands)
      refute manager.remove(entry)
      assert_equal "stop\nstop\nremove\n", File.read(events)
      assert_path_exists entry.fetch("snapshot")

      commands = { "stop" => "printf 'stop\\n' >> events", "remove" => "printf 'remove\\n' >> events" }
      manager = Brunch::Managers::Command.new("commands" => commands)
      assert manager.remove(entry)
      assert_path_exists entry.fetch("snapshot")
    end
  end

  def test_local_process_worktree_writes_log_in_control_directory
    with_entry do |entry|
      manager = Brunch::Managers::LocalProcess.new("command" => "printf done")
      worktree_entry = entry.merge("source_type" => "worktree")
      assert manager.start(worktree_entry)
      assert_equal File.join(entry.fetch("control"), ".brunch.log"), worktree_entry.fetch("log_path")
      50.times do
        break if File.exist?(worktree_entry.fetch("log_path"))

        sleep 0.01
      end
      assert_path_exists worktree_entry.fetch("log_path")
    ensure
      manager&.stop(worktree_entry) if worktree_entry
    end
  end

  def test_command_manager_missing_action_and_unknown_status
    with_entry do |entry|
      manager = Brunch::Managers::Command.new("commands" => {})
      assert_equal "unknown", manager.status(entry)
      error = assert_raises(Brunch::Errors::OperationError) { manager.start(entry) }
      assert_includes error.message, "Missing commands.start"
    end
  end

  def test_local_process_logs_and_stale_pid
    with_entry do |entry|
      manager = Brunch::Managers::LocalProcess.new("command" => "true")
      _out, err = capture_io { refute manager.logs(entry) }
      assert_includes err, "not supported"
      path = File.join(entry.fetch("snapshot"), "run.log")
      File.write(path, (1..105).map { |number| "#{number}\n" }.join)
      out, = capture_io { assert manager.logs(entry.merge("log_path" => path)) }
      refute_includes out.lines, "1\n"
      assert_includes out, "105\n"
      _out, err = capture_io { refute manager.logs(entry.merge("log_path" => path), "--follow") }
      assert_includes err, "not supported"
      assert manager.stop(entry)
      assert manager.stop(entry.merge("pid" => 999_999_999))
      refute manager.healthy?(entry.merge("pid" => 999_999_999))
      assert_equal "stopped", manager.status(entry.merge("pid" => 999_999_999))
    end
  end

  def test_local_process_logs_handles_empty_and_large_files
    with_entry do |entry|
      manager = Brunch::Managers::LocalProcess.new("command" => "true")
      path = File.join(entry.fetch("snapshot"), "run.log")
      File.write(path, "")
      output, = capture_io { assert manager.logs(entry.merge("log_path" => path)) }
      assert_empty output

      File.open(path, "w") { |file| 10_000.times { |number| file.puts("line #{number}") } }
      output, = capture_io { assert manager.logs(entry.merge("log_path" => path)) }
      assert_equal 100, output.lines.size
      assert_equal "line 9900\n", output.lines.first
      assert_equal "line 9999\n", output.lines.last
    end
  end

  def test_local_process_does_not_signal_reused_pid_or_unverified_legacy_process
    with_entry do |entry|
      manager = Brunch::Managers::LocalProcess.new("command" => "true")
      tracked = entry.merge("pid" => 123, "process_started" => "original")
      process = { started: "replacement", group: 123, state: "S" }
      signals = []
      Brunch::ProcessInspector.stub(:live_group?, false) do
        Process.stub(:kill, lambda { |signal, pid|
          signals << [signal, pid]
          1
        }) do
          Brunch::ProcessInspector.stub(:process_info, ->(_pid) { process }) do
            refute manager.stop(tracked)
            refute manager.healthy?(tracked)
            assert_equal [[0, -123]], signals

            signals.clear
            process[:started] = "original"
            process[:group] = 456
            refute manager.stop(tracked)
            refute manager.healthy?(tracked)
            assert_equal [[0, -123]], signals

            signals.clear
            process[:group] = 123
            refute manager.stop(entry.merge("pid" => 123))
            refute manager.healthy?(entry.merge("pid" => 123))
            assert_equal "unknown", manager.status(entry.merge("pid" => 123))
            process[:started] = "replacement"
            assert_equal "stopped", manager.status(tracked)
            assert_equal [[0, -123], [0, 123]], signals
          end
        end
      end
    end
  end

  def test_local_process_does_not_record_an_unverified_process_identity
    with_entry do |entry|
      manager = Brunch::Managers::LocalProcess.new("command" => "true")
      process = nil
      entry["process_started"] = "old"
      Process.stub(:spawn, ->(*_arguments, **_options) { 123 }) do
        Process.stub(:detach, proc {}) do
          Brunch::ProcessInspector.stub(:process_info, ->(_pid) { process }) do
            refute manager.start(entry)
            refute entry.key?("process_started")
            process = { started: "now", group: 456, state: "S" }
            refute manager.start(entry)
            refute entry.key?("process_started")
            process[:group] = 123
            process[:state] = "Z"
            refute manager.start(entry)
            refute entry.key?("process_started")
          end
        end
      end
    end
  end

  def test_launcher_closes_start_gate_on_errors_and_can_start_without_checkpoint
    with_entry do |entry|
      launcher = Brunch::LocalProcessLauncher.new(entry, { "command" => "printf x > started" }, {})
      assert launcher.start
      Timeout.timeout(2) { sleep 0.01 until File.exist?(File.join(entry.fetch("snapshot"), "started")) }

      missing = Brunch::LocalProcessLauncher.new({}, { "command" => "true" }, {})
      assert_raises(KeyError) { missing.start }

      writer = nil
      launcher.define_singleton_method(:launch) do
        reader, writer = IO.pipe
        reader.close
        @gate_writer = writer
        123
      end
      launcher.define_singleton_method(:record_identity) { |_pid| true }
      Process.stub(:detach, proc {}) { refute launcher.start }
      assert writer.closed?
    end
  end

  def test_launcher_closes_child_read_descriptor_if_spawn_closes_it
    with_entry do |entry|
      launcher = Brunch::LocalProcessLauncher.new(entry, { "command" => "true" }, {})
      Process.stub(:spawn, lambda { |*_args, **options|
        options.fetch(3).close
        123
      }) do
        assert_equal 123, launcher.launch
      end
      launcher.instance_variable_get(:@gate_writer).close
    end
  end

  def test_process_inspector_handles_unavailable_ps_for_group_scan
    failure = Struct.new(:success?).new(false)
    Open3.stub(:capture2, ["", failure]) { refute Brunch::ProcessInspector.live_group?(123) }
    Open3.stub(:capture2, ->(*_args, **_options) { raise Errno::ENOENT }) do
      refute Brunch::ProcessInspector.live_group?(123)
    end
  end

  def test_local_process_treats_absent_process_as_stopped_and_preserves_unverified_live_pid
    with_entry do |entry|
      manager = Brunch::Managers::LocalProcess.new("command" => "true")
      tracked = entry.merge("pid" => 123, "process_started" => "original")
      assert manager.stop(entry)
      refute manager.healthy?(entry)
      assert_equal "stopped", manager.status(entry)

      Brunch::ProcessInspector.stub(:process_info, nil) do
        Brunch::ProcessInspector.stub(:live_group?, false) do
          Process.stub(:kill, ->(_signal, _pid) { raise Errno::ESRCH }) do
            assert manager.stop(tracked)
            assert_equal "stopped", manager.status(entry.merge("pid" => 123))
          end
          Process.stub(:kill, ->(_signal, _pid) { raise Errno::EPERM }) do
            refute manager.stop(tracked)
          end
          Process.stub(:kill, ->(_signal, _pid) { 1 }) do
            refute manager.stop(tracked)
          end
          refute manager.healthy?(tracked)
          Brunch::LocalProcessState.stub(:live_group?, true) do
            refute manager.stop(entry.merge("pid" => 123))
          end
        end
      end

      process = { started: "replacement", group: 123, state: "S" }
      Brunch::ProcessInspector.stub(:process_info, ->(_pid) { process }) do
        Process.stub(:kill, ->(_signal, _pid) { raise Errno::ESRCH }) do
          assert manager.stop(tracked)
          process[:state] = "Z"
          assert manager.stop(tracked)
        end
        refute manager.healthy?(tracked)
      end
    end
  end

  def test_local_process_stop_waits_for_group_and_reports_failed_termination
    with_entry do |entry|
      manager = Brunch::Managers::LocalProcess.new("command" => "true")
      tracked = entry.merge("pid" => 123, "process_started" => "original")
      process = { started: "original", group: 123, state: "S" }
      signals = []
      group_checks = [true, false]
      manager.define_singleton_method(:sleep) { |_seconds| nil }
      Brunch::ProcessInspector.stub(:process_info, ->(_pid) { process }) do
        Brunch::ProcessInspector.stub(:live_group?, ->(_pid) { group_checks.shift }) do
          Process.stub(:kill, lambda { |signal, pid|
            signals << [signal, pid]
            1
          }) do
            assert manager.stop(tracked)
          end
        end
        assert_equal [["TERM", -123], [0, -123], [0, -123]], signals

        Brunch::ProcessInspector.stub(:live_group?, true) do
          Process.stub(:kill, ->(_signal, _pid) { 1 }) do
            refute manager.stop(tracked)
          end
          Process.stub(:kill, ->(_signal, _pid) { raise Errno::EPERM }) do
            refute manager.stop(tracked)
            assert Brunch::LocalProcessState.group_running?(123)
          end
        end
        Process.stub(:kill, ->(_signal, _pid) { raise Errno::ESRCH }) do
          assert manager.stop(tracked)
        end
      end
    end
  end

  def test_local_process_tracks_live_child_after_group_leader_exits
    with_entry do |entry|
      pid = Process.spawn("sh", "-c", "sleep 30 & sleep 0.2", pgroup: true, out: File::NULL, err: File::NULL)
      info = Brunch::ProcessInspector.process_info(pid)
      assert info
      Process.wait(pid)
      tracked = entry.merge("pid" => pid, "process_started" => info.fetch(:started))
      manager = Brunch::Managers::LocalProcess.new("command" => "true")
      assert_equal "running", manager.status(tracked)
      assert manager.healthy?(tracked)
      assert manager.stop(tracked)
      assert_equal "stopped", manager.status(tracked)
    ensure
      begin
        Process.kill("KILL", -pid) if pid
      rescue Errno::ESRCH
        nil
      end
    end
  end

  def test_command_manager_status_health_logs_and_missing_command
    with_entry do |entry|
      manager = Brunch::Managers::Command.new("commands" => {
                                                "start" => "true", "stop" => "true", "remove" => "true", "status" => "true",
                                                "health" => "true", "logs" => "test \"$1\" = --follow"
                                              })
      assert manager.create(entry)
      assert_equal "running", manager.status(entry)
      assert manager.healthy?(entry)
      assert manager.logs(entry, "--follow")
      manager = Brunch::Managers::Command.new("commands" => {
                                                "start" => "false", "stop" => "true", "remove" => "false", "status" => "false"
                                              })
      refute manager.start(entry)
      assert_equal "stopped", manager.status(entry)
      refute manager.healthy?(entry)
      _out, err = capture_io { refute manager.logs(entry) }
      assert_includes err, "not supported"
      refute manager.remove(entry)
      assert_path_exists entry.fetch("snapshot")
      assert_raises(Brunch::Errors::OperationError) { Brunch::Managers.build("manager" => "missing") }
    end
  end
end
