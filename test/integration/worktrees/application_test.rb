# frozen_string_literal: true

require_relative "../../support/worktree_contract_support"

class WorktreeApplicationTest < WorktreeContractSupport
  def test_custom_manager_can_be_configured_and_run_without_orchestrator_changes
    with_repo do |_default_cli, root|
      events = []
      manager_class = Class.new(Brunch::Managers::Base) do
        define_singleton_method(:configuration_keys) { ["test_option"] }
        define_singleton_method(:validate_configuration!) do |value|
          raise Brunch::Errors::ConfigurationError, "test_option is required." unless value["test_option"] == "enabled"
        end
        define_method(:start) do |_entry|
          events << :start
          true
        end
        define_method(:stop) do |_entry|
          events << :stop
          true
        end
        define_method(:remove) do |entry|
          events << :remove
          super(entry)
        end
      end
      registry = Brunch::Managers::MANAGER_TYPES.merge("test" => manager_class)
      configuration = Brunch::Configuration.new(manager_types: registry)
      factory = Object.new
      factory.define_singleton_method(:build) { |value| Brunch::Managers.build(value, registry) }
      cli = Brunch::CLI.new(configuration: configuration, manager_factory: factory)

      File.write(File.join(root, "brunch.yml"), "manager: test\ntest_option: disabled\n")
      assert_raises(Brunch::Errors::ConfigurationError) { configuration.load(root) }
      File.write(File.join(root, "brunch.yml"), "manager: test\ntest_option: enabled\n")
      assert_equal "enabled", configuration.load(root).fetch("test_option")
      assert_equal 0, cli.start(["activate"])
      assert_equal 0, cli.start(["stop"])
      assert_equal 0, cli.start(["worktree-event", "worktree-removed", root])
      assert_equal %i[start stop remove stop], events
      assert_empty cli.send(:state).fetch("worktrees")
    end
  end

  def test_dispatch_covers_worktree_commands_and_rejects_other_branch
    with_repo do |cli, root|
      calls = []
      lifecycle_methods = %i[activate stop cleanup repair remove move]
      (lifecycle_methods + %i[worktree_status worktree_ports worktree_port worktree_logs worktree_run worktree_doctor
                              worktree_watch]).each do |method|
        target = lifecycle_methods.include?(method) ? cli.send(:environment_lifecycle) : cli.send(:command_router)
        target.define_singleton_method(method) { |*args, **kwargs| calls << [method, args, kwargs] }
      end
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-repaired", root])
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-removed", root])
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-moved", root, root])
      assert_equal 0, cli.send(:command_router).dispatch(["restart"])
      assert_equal 0, cli.send(:command_router).dispatch(["stop"])
      assert_equal 0, cli.send(:command_router).dispatch(["cleanup"])
      assert_equal 0, cli.send(:command_router).dispatch(["status"])
      assert_equal 0, cli.send(:command_router).dispatch(["list"])
      assert_equal 0, cli.send(:command_router).dispatch(["ports"])
      assert_equal 0, cli.send(:command_router).dispatch(["watch"])
      assert_equal 0, cli.send(:command_router).dispatch(["port"])
      assert_equal 0, cli.send(:command_router).dispatch(%w[port web 3000])
      assert_equal 0, cli.send(:command_router).dispatch(["logs", "--follow"])
      assert_equal 0, cli.send(:command_router).dispatch(["run", "--", "true"])
      assert_equal 64, cli.send(:command_router).dispatch(["exec", "--", "true"])
      assert_equal 0, cli.send(:command_router).dispatch(["doctor"])
      assert_equal 64, cli.send(:command_router).dispatch(["unexpected"])
      assert_raises(Brunch::Errors::OperationError) { cli.send(:command_router).dispatch(%w[start another]) }
      ref = cli.send(:git_repository).worktree_ref(root).first
      assert_equal 0, cli.send(:command_router).dispatch(["start", ref])
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-created", root])
      assert_includes calls, [:activate, [root], { force: true }]
      assert_includes calls, [:repair, [root], {}]
      assert_includes calls, [:worktree_logs, [["--follow"]], {}]
    end
  end

  def test_status_ports_logs_run_and_doctor_on_active_worktree
    with_repo do |cli, root|
      assert_equal 0, cli.start(["activate"])
      port = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).first.fetch("port")
      out, = capture_io do
        cli.send(:command_router).send(:worktree_status)
        cli.send(:command_router).send(:worktree_ports)
        cli.send(:command_router).send(:worktree_port)
      end
      assert_includes out, root
      assert_includes out, port.to_s
      assert cli.send(:command_router).send(:worktree_logs, ["--follow"])
      cli.send(:command_router).send(:worktree_run, [Gem.ruby, "-e", "File.write('proof', ENV.fetch('BRUNCH_PORT'))"])
      assert_equal port.to_s, File.read(File.join(root, "proof"))
      assert_raises(Brunch::Errors::OperationError) { cli.send(:command_router).send(:worktree_run, [Gem.ruby, "-e", "exit 1"]) }

      hooks = File.join(root, ".git", "hooks")
      Brunch::Hooks::EVENTS.each { |event| File.write(File.join(hooks, event), "Brunch::Hooks.dispatch\n") }
      cli.send(:doctor).define_singleton_method(:system) { |*_args, **_kwargs| true }
      out, = capture_io { cli.send(:command_router).send(:worktree_doctor) }
      assert_includes out, "OK Unique ports"
      assert_includes out, "OK Git worktree paths"
      File.write(File.join(hooks, Brunch::Hooks::EVENTS.first), "bad\n")
      out, = capture_io { assert_raises(Brunch::Errors::OperationError) { cli.send(:command_router).send(:worktree_doctor) } }
      assert_includes out, "FAIL Brunch hooks"
    end
  end

  def test_worktree_reporting_without_active_environment
    with_repo do |cli, root|
      out, = capture_io { cli.send(:command_router).send(:worktree_status) }
      [[:worktree_port], [:worktree_logs, []], [:worktree_run, ["true"]], [:stop, root]].each do |method, *arguments|
        target = method == :stop ? cli.send(:environment_lifecycle) : cli.send(:command_router)
        error = assert_raises(Brunch::CLI::OperationError) { target.send(method, *arguments) }
        assert_includes error.message, "No Brunch environment"
      end
      assert_includes out, "No Brunch environment"
    end
  end

  def test_worktree_operations_without_environment_return_nonzero
    with_repo do |cli, _root|
      [%w[port], %w[stop], %w[logs], %w[run -- true]].each do |command|
        _output, error = capture_io { assert_equal 1, cli.start(command) }
        assert_includes error, "No Brunch environment"
      end
    end
  end

  def test_failed_logs_command_returns_nonzero
    with_repo do |cli, root|
      File.write(File.join(root, "brunch.yml"), <<~YAML)
        manager: command
        commands:
          start: "true"
          stop: "true"
          remove: "true"
          logs: "false"
      YAML
      assert_equal 0, cli.start(["activate"])

      _output, error = capture_io { assert_equal 1, cli.start(["logs"]) }
      assert_includes error, "Could not read logs for main."
    end
  end

  def test_repair_selects_move_or_activation
    with_repo do |cli, root|
      id = cli.send(:git_repository).worktree_identity(root)
      calls = []
      current_state = { "worktrees" => { id => { "path" => "/old/path" } } }
      maintenance = cli.send(:worktree_maintenance)
      cli.send(:state_repository).define_singleton_method(:read) { current_state }
      maintenance.define_singleton_method(:move) { |*args| calls << [:move, args] }
      cli.send(:worktree_activator).define_singleton_method(:activate) { |*args| calls << [:activate, args] }
      cli.send(:environment_lifecycle).repair(root)
      assert_equal [:move, ["/old/path", root]], calls.last
      current_state = { "worktrees" => { id => { "path" => root } } }
      cli.send(:environment_lifecycle).repair(root)
      assert_equal [:activate, [root]], calls.last
      current_state = { "worktrees" => {} }
      cli.send(:environment_lifecycle).repair(root)
      assert_equal [:activate, [root]], calls.last
      missing_parent = File.join(root, "missing", "child")
      assert_equal missing_parent, cli.send(:git_repository).canonical_worktree_path(missing_parent)
    end
  end

  def test_compose_activation_copies_worktree_compose_file_to_control_directory
    with_repo do |cli, root|
      File.write(File.join(root, "compose.yaml"), "services: {}\n")
      File.open(File.join(root, "brunch.yml"), "a") { |file| file.write("manager: docker_compose\n") }
      manager = Brunch::Managers::DockerCompose.new({})
      manager.define_singleton_method(:available?) { true }
      manager.define_singleton_method(:port_available?) { |_port, **_options| true }
      manager.define_singleton_method(:start) { |_entry| true }
      Brunch::Managers.stub(:build, manager) do
        out, = capture_io { cli.send(:environment_lifecycle).activate(root) }
        assert_includes out, "Started"
      end
      record, active = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state))
      assert_equal root, record.fetch("path")
      assert_equal "services: {}\n", File.read(File.join(active.fetch("control"), "compose.yaml"))
    end
  end

  def test_injected_manager_factory_serves_lifecycle_and_branch_reconciliation
    with_repo do |_cli, root|
      manager = ManagerDouble.new
      factory = Object.new
      factory.define_singleton_method(:build) { |_configuration| manager }
      cli = Brunch::CLI.new(manager_factory: factory)

      cli.send(:environment_lifecycle).activate(root)
      cli.send(:branch_environment_store).remove("main")

      assert_includes manager.events, [:start, "main"]
      assert_includes manager.events, [:remove, "main"]
      assert_empty cli.send(:state).fetch("worktrees")
    end
  end
end
