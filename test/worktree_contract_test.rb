# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"
require_relative "../lib/brunch"

class WorktreeContractTest < Minitest::Test
  class ManagerDouble
    attr_accessor :available, :prepare_result, :create_result, :start_result, :stop_result, :resume_result, :reset_result, :remove_result,
                  :status_result
    attr_reader :events

    def initialize
      @events = []
      @available = true
      @prepare_result = true
      @create_result = true
      @start_result = true
      @stop_result = true
      @resume_result = true
      @reset_result = true
      @remove_result = true
      @status_result = "unknown"
    end

    def available? = available
    def prepare_environment(_entry, **_options) = prepare_result
    def status(_entry) = status_result
    def port_available?(_port, **_options) = true

    def create(entry)
      events << [:create, entry.fetch("ref")]
      create_result
    end

    def start(entry)
      events << [:start, entry.fetch("ref")]
      start_result
    end

    def stop(entry)
      events << [:stop, entry.fetch("ref")]
      stop_result
    end

    def resume(entry)
      events << [:resume, entry.fetch("ref")]
      resume_result
    end

    def reset(entry)
      events << [:reset, entry.fetch("ref")]
      reset_result
    end

    def remove(entry)
      events << [:remove, entry.fetch("ref")]
      remove_result
    end
  end

  def with_repo
    Dir.mktmpdir("brunch-worktree-test") do |directory|
      root = File.realpath(directory)
      assert system("git", "-C", root, "init", "--quiet", "-b", "main", out: File::NULL)
      assert system("git", "-C", root, "config", "maintenance.auto", "false")
      assert system("git", "-C", root, "config", "user.email", "test@example.com")
      assert system("git", "-C", root, "config", "user.name", "Test")
      File.write(File.join(root, "brunch.yml"), <<~YAML)
        manager: command
        commands:
          start: "true"
          stop: "true"
          remove: "true"
          logs: "echo logs:$1"
      YAML
      File.write(File.join(root, "app.txt"), "hello\n")
      assert system("git", "-C", root, "add", ".")
      assert system("git", "-C", root, "commit", "--quiet", "-m", "initial")
      Dir.chdir(root) { yield Brunch::CLI.new, root }
    end
  end

  def without_reflog(&)
    original_capture = Open3.method(:capture2)
    Open3.stub(:capture2, lambda { |*arguments|
      arguments[1] == "reflog" ? ["", Struct.new(:success?).new(false)] : original_capture.call(*arguments)
    }, &)
  end

  def test_current_worktree_entry_handles_record_without_environments
    with_repo do |cli, root|
      id = cli.send(:git_repository).worktree_identity(root)
      record = { "path" => root, "current" => "main" }
      data = { "worktrees" => { id => record } }
      assert_equal [record, nil], cli.send(:command_router).send(:current_worktree_entry, data)
    end
  end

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
      %i[worktree_activate worktree_stop worktree_cleanup worktree_status worktree_ports worktree_port worktree_logs
         worktree_run worktree_doctor worktree_repair worktree_remove worktree_move worktree_watch].each do |method|
        lifecycle_methods = %i[worktree_activate worktree_stop worktree_cleanup worktree_repair worktree_remove worktree_move]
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
      assert_includes calls, [:worktree_activate, [root], { force: true }]
      assert_includes calls, [:worktree_repair, [root], {}]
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
      [[:worktree_port], [:worktree_logs, []], [:worktree_run, ["true"]], [:worktree_stop, root]].each do |method, *arguments|
        target = method == :worktree_stop ? cli.send(:environment_lifecycle) : cli.send(:command_router)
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

  def test_repair_selects_move_or_activation
    with_repo do |cli, root|
      id = cli.send(:git_repository).worktree_identity(root)
      calls = []
      current_state = { "worktrees" => { id => { "path" => "/old/path" } } }
      maintenance = cli.send(:worktree_maintenance)
      cli.send(:state_repository).define_singleton_method(:read) { current_state }
      maintenance.define_singleton_method(:worktree_move) { |*args| calls << [:move, args] }
      cli.send(:worktree_activator).define_singleton_method(:worktree_activate) { |*args| calls << [:activate, args] }
      cli.send(:environment_lifecycle).worktree_repair(root)
      assert_equal [:move, ["/old/path", root]], calls.last
      current_state = { "worktrees" => { id => { "path" => root } } }
      cli.send(:environment_lifecycle).worktree_repair(root)
      assert_equal [:activate, [root]], calls.last
      current_state = { "worktrees" => {} }
      cli.send(:environment_lifecycle).worktree_repair(root)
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
        out, = capture_io { cli.send(:environment_lifecycle).worktree_activate(root) }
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

      cli.send(:environment_lifecycle).worktree_activate(root)
      cli.send(:branch_reconciler).remove_branch_environments("main")

      assert_includes manager.events, [:start, "main"]
      assert_includes manager.events, [:remove, "main"]
      assert_empty cli.send(:state).fetch("worktrees")
    end
  end

  def test_auto_ports_render_a_private_compose_file_and_persist_assignments
    with_repo do |cli, root|
      File.write(File.join(root, "compose.yaml"), "services: {}\n")
      File.write(File.join(root, "brunch.yml"), "manager: docker_compose\nports: auto\n")
      manager = ManagerDouble.new
      manager.define_singleton_method(:render_compose) do |_entry|
        [<<~YAML, nil]
          services:
            web:
              ports:
                - target: 3000
                  published: "3000"
                  protocol: tcp
            mail:
              ports:
                - target: 8025
                  published: "8025"
                  protocol: tcp
        YAML
      end
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        record = cli.send(:state).fetch("worktrees").values.first
        entry = record.fetch("environments").fetch("main")
        hosts = entry.fetch("ports").map { |mapping| mapping.fetch("host") }
        assert_equal [3000, 8025], hosts
        assert_equal 3000, entry.fetch("port")
        assert_path_exists entry.fetch("rendered_compose")
        rendered = YAML.safe_load_file(entry.fetch("rendered_compose"))
        assert_equal 8025, rendered.fetch("services").fetch("mail").fetch("ports").first.fetch("published")
        output, = capture_io { cli.send(:command_router).send(:worktree_port, "mail", "8025") }
        assert_equal "8025\n", output
        output, = capture_io { cli.send(:command_router).send(:worktree_status) }
        assert_includes output, "mail:8025/tcp → 127.0.0.1:8025"
      end
    end
  end

  def test_auto_ports_renders_two_publications_of_the_same_container_port
    with_repo do |cli, root|
      File.write(File.join(root, "compose.yaml"), "services: {}\n")
      File.write(File.join(root, "brunch.yml"), "manager: docker_compose\nports: auto\n")
      manager = ManagerDouble.new
      manager.define_singleton_method(:render_compose) do |_entry|
        ["services:\n  web:\n    ports:\n      - '8080:80'\n      - '8081:80'\n", nil]
      end
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
      end
      entry = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      assert_equal([8080, 8081], entry.fetch("ports").map { |mapping| mapping.fetch("host") })
      rendered = YAML.safe_load_file(entry.fetch("rendered_compose"))
      assert_equal ["8080:80", "8081:80"], rendered.fetch("services").fetch("web").fetch("ports")
    end
  end

  def test_auto_ports_reuse_known_mappings_and_fall_back_when_preferred_port_is_taken
    with_repo do |_cli, _root|
      manager = ManagerDouble.new
      data = { "worktrees" => {
        "other" => { "port" => 3001, "ports" => [{ "service" => "other", "target" => 3001, "protocol" => "tcp", "host_ip" => "", "host" => 3001 }] },
        "current" => { "port" => 3000, "ports" => [{ "service" => "web", "target" => 3000, "protocol" => "tcp", "host_ip" => "",
                                                     "published" => 3000, "host" => 3000 }] }
      } }
      mappings = [{ "service" => "web", "target" => 3000, "protocol" => "tcp", "host_ip" => "", "published" => 3000 },
                  { "service" => "mail", "target" => 8025, "protocol" => "tcp", "host_ip" => "", "published" => 3001 }]
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data, manager: manager, mappings: mappings)
      assignments = Brunch::PortAllocator.new.reserve_compose_ports(request)
      hosts = assignments.map { |mapping| mapping.fetch("host") }
      assert_equal [3000, 3002], hosts
      assert_equal 2, data.fetch("worktrees").fetch("current").fetch("ports").length
    end
  end

  def test_auto_ports_assigns_distinct_hosts_to_same_target_and_reuses_them_after_reordering
    with_repo do |_cli, _root|
      manager = ManagerDouble.new
      data = { "worktrees" => { "current" => { "port" => 8080, "ports" => [] } } }
      mappings = [8080, 8081].map do |published|
        { "service" => "web", "target" => 3000, "protocol" => "tcp", "host_ip" => "", "published" => published }
      end
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data, manager: manager, mappings: mappings)
      first = Brunch::PortAllocator.new.reserve_compose_ports(request)
      assert_equal([8080, 8081], first.map { |mapping| mapping.fetch("host") })
      request.mappings = mappings.reverse
      reordered = Brunch::PortAllocator.new.reserve_compose_ports(request)
      assert_equal([8081, 8080], reordered.map { |mapping| mapping.fetch("host") })
      assert_equal 2, data.fetch("worktrees").fetch("current").fetch("ports").length
    end
  end

  def test_auto_ports_does_not_reuse_a_host_twice_during_one_allocation
    with_repo do |_cli, _root|
      manager = ManagerDouble.new
      data = { "worktrees" => { "current" => { "port" => 3000, "ports" => [] } } }
      mappings = %w[web mail].map do |service|
        { "service" => service, "target" => 3000, "protocol" => "tcp", "host_ip" => "", "published" => 3000 }
      end
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data, manager: manager, mappings: mappings)
      assignments = Brunch::PortAllocator.new.reserve_compose_ports(request)
      assert_equal([3000, 3001], assignments.map { |mapping| mapping.fetch("host") })
    end
  end

  def test_auto_ports_repairs_duplicate_or_conflicting_saved_hosts
    with_repo do |_cli, _root|
      manager = ManagerDouble.new
      mappings = [8080, 8081].map do |published|
        { "service" => "web", "target" => 3000, "protocol" => "tcp", "host_ip" => "", "published" => published }
      end
      known = mappings.map { |mapping| mapping.merge("host" => 3000) }
      data = { "worktrees" => { "current" => { "port" => 3000, "ports" => known } } }
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data, manager: manager, mappings: mappings)
      repaired = Brunch::PortAllocator.new.reserve_compose_ports(request)
      assert_equal([3000, 8081], repaired.map { |mapping| mapping.fetch("host") })

      data.fetch("worktrees")["other"] = { "port" => 3000 }
      reassigned = Brunch::PortAllocator.new.reserve_compose_ports(request)
      assert_equal([8080, 8081], reassigned.map { |mapping| mapping.fetch("host") })
    end
  end

  def test_auto_ports_skips_udp_port_held_by_another_process
    with_repo do |_cli, _root|
      udp = UDPSocket.new
      udp.bind("127.0.0.1", 0)
      occupied = udp.addr[1]
      data = { "worktrees" => { "current" => { "port" => occupied, "ports" => [] } } }
      mapping = { "service" => "dns", "target" => 53, "protocol" => "udp", "host_ip" => "127.0.0.1", "published" => occupied }
      manager = Brunch::Managers::Base.new({})
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data, manager: manager, mappings: [mapping])
      assignments = Brunch::PortAllocator.new.reserve_compose_ports(request)
      refute_equal occupied, assignments.first.fetch("host")
      assert Brunch::CLI::PORT_RANGE.cover?(assignments.first.fetch("host"))
    ensure
      udp&.close unless udp&.closed?
    end
  end

  def test_auto_ports_falls_back_when_published_host_is_outside_allocation_range
    with_repo do |_cli, _root|
      manager = ManagerDouble.new
      data = { "worktrees" => { "current" => { "port" => 3000, "ports" => [] } } }
      mapping = { "service" => "web", "target" => 80, "protocol" => "tcp", "host_ip" => "", "published" => 65_535 }
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data, manager: manager, mappings: [mapping])
      assert_equal 65_535, Brunch::PortAllocator.new.reserve_compose_ports(request).first.fetch("host")
      manager.define_singleton_method(:port_available?) do |port, **_options|
        port != 65_535
      end
      data.fetch("worktrees").fetch("current")["ports"] = []
      assert_equal Brunch::CLI::PORT_RANGE.begin,
                   Brunch::PortAllocator.new.reserve_compose_ports(request).first.fetch("host")
    end
  end

  def test_port_allocation_reports_exhaustion_without_changing_assignments
    with_repo do |_cli, _root|
      manager = ManagerDouble.new
      occupied = Brunch::CLI::PORT_RANGE.map { |port| { "host" => port } }
      data = { "worktrees" => { "other" => { "ports" => occupied }, "current" => { "port" => nil, "ports" => [] } } }
      search = Brunch::PortAllocator::Search.new(id: "current", data: data, manager: manager)
      error = assert_raises(Brunch::Errors::OperationError) { Brunch::PortAllocator.new.worktree_port_for(search) }
      assert_includes error.message, "No free port"
      assert_empty data.fetch("worktrees").fetch("current").fetch("ports")
    end
  end

  def test_auto_ports_reports_render_and_yaml_errors_and_formats_port_labels
    with_repo do |cli, root|
      entry = { "compose_file" => "compose.yaml", "control" => File.join(root, "control"), "project" => "project",
                "snapshot" => root, "port" => 3000, "ref" => "main" }
      manager = ManagerDouble.new
      render_result = [nil, "broken"]
      manager.define_singleton_method(:render_compose) { |_entry| render_result }
      error = assert_raises(Brunch::Errors::OperationError) { cli.send(:compose_renderer).render(root, entry, manager) }
      assert_includes error.message, "Could not render compose.yaml"
      render_result = ["not: [yaml", nil]
      assert_raises(Brunch::CLI::ConfigurationError) { cli.send(:compose_renderer).render(root, entry, manager) }
      port_entry = entry.merge("ports" => [{ "service" => "mail", "target" => 8025, "protocol" => "tcp", "host" => 8025 }])
      assert_equal "mail:8025/tcp→8025", Brunch::PortDescription.label(port_entry)
      id = cli.send(:git_repository).worktree_identity(root)
      cli.send(:state_repository).with_state_lock do |data|
        data["worktrees"][id] = { "path" => root, "current" => "main", "environments" => { "main" => port_entry } }
      end
      error = assert_raises(Brunch::CLI::OperationError) { cli.send(:command_router).send(:worktree_port, "missing", "1") }
      assert_includes error.message, "No published port"
    end
  end

  def test_auto_ports_accepts_a_compose_file_without_published_ports
    with_repo do |cli, root|
      entry = { "compose_file" => "compose.yaml", "control" => File.join(root, "control"), "project" => "project",
                "snapshot" => root, "port" => 3000, "ref" => "main" }
      manager = ManagerDouble.new
      manager.define_singleton_method(:render_compose) { |_entry| ["services:\n  worker:\n    image: busybox\n", nil] }
      id = cli.send(:git_repository).worktree_identity(root)
      cli.send(:state_repository).with_state_lock { |data| data["worktrees"][id] = { "path" => root, "port" => 3000, "environments" => {} } }
      rendered = cli.send(:compose_renderer).render(root, entry, manager)
      assert_empty rendered.fetch("ports")
      assert_equal 3000, rendered.fetch("port")
    end
  end

  def test_worktree_event_ignores_absent_directories_and_activates_existing_ones
    with_repo do |cli, root|
      calls = []
      cli.send(:environment_lifecycle).define_singleton_method(:worktree_activate) { |*_args| calls << :activate }
      cli.send(:environment_lifecycle).define_singleton_method(:worktree_repair) { |*_args| calls << :repair }
      missing = File.join(root, "missing")
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-created", missing])
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-repaired", missing])
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-created", root])
      assert_equal 0, cli.send(:command_router).dispatch(["worktree-event", "worktree-repaired", root])
      assert_equal %i[activate repair], calls
    end
  end

  def test_invalid_and_unborn_git_worktrees_are_rejected
    Dir.mktmpdir("brunch-unborn-worktree") do |directory|
      root = File.realpath(directory)
      cli = Brunch::CLI.new
      assert_raises(Brunch::Errors::OperationError) { cli.send(:git_repository).worktree_identity(root) }
      assert system("git", "-C", root, "init", "--quiet", out: File::NULL)
      assert_raises(Brunch::Errors::OperationError) { cli.send(:git_repository).worktree_ref(root) }
    end
  end

  def test_detached_head_has_stable_ref_and_port_search_skips_reserved_ports
    with_repo do |cli, root|
      assert system("git", "-C", root, "checkout", "--detach", "--quiet", out: File::NULL)
      ref, head = cli.send(:git_repository).worktree_ref(root)
      assert_equal "detached-#{head[0, 12]}", ref
      manager = ManagerDouble.new
      data = { "worktrees" => { "existing" => { "port" => 30_000 }, "other" => { "port" => 30_001 } } }
      search = Brunch::PortAllocator::Search.new(id: "new", data: data, manager: manager, base: 30_000)
      assert_equal 30_002, Brunch::PortAllocator.new.worktree_port_for(search)
    end
  end

  def test_activation_rejects_unavailable_manager_and_missing_compose
    with_repo do |cli, root|
      manager = ManagerDouble.new
      File.write(File.join(root, "brunch.yml"), "manager: docker_compose\n")
      manager.available = false
      Brunch::Managers.stub(:build, manager) do
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root) }
      end
      manager = Brunch::Managers::DockerCompose.new({})
      manager.define_singleton_method(:available?) { true }
      manager.define_singleton_method(:port_available?) { |_port, **_options| true }
      Brunch::Managers.stub(:build, manager) do
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root) }
      end
      assert_empty(cli.send(:state).fetch("worktrees").values.flat_map { |record| record.fetch("environments").values })
    end
  end

  def test_interrupted_create_and_start_can_be_retried
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        manager.create_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root) }
        _record, entry = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state))
        assert_equal "starting", entry.fetch("status")

        manager.create_result = true
        manager.start_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root) }
        manager.start_result = true
        out, = capture_io { cli.send(:environment_lifecycle).worktree_activate(root) }
        assert_includes out, "Started"
        _record, entry = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state))
        assert_equal "running", entry.fetch("status")
        assert_includes manager.events, [:reset, "main"]
      end
    end
  end

  def test_failed_manager_preparation_preserves_retryable_state
    with_repo do |cli, root|
      manager = ManagerDouble.new
      manager.prepare_result = false
      Brunch::Managers.stub(:build, manager) do
        error = assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root) }
        assert_equal "Could not prepare environment for #{root}.", error.message
        record = cli.send(:state).fetch("worktrees").values.first
        assert_empty record.fetch("environments")

        manager.prepare_result = true
        cli.send(:environment_lifecycle).worktree_activate(root)
        entry = cli.send(:state).fetch("worktrees").values.first.fetch("environments").values.first
        assert_equal "running", entry.fetch("status")
      end
    end
  end

  def test_remove_tolerates_record_disappearing_before_worktree_lock
    with_repo do |cli, root|
      cli.send(:environment_lifecycle).worktree_activate(root)
      repository = cli.send(:state_repository)
      original_lock = repository.method(:with_worktree_lock)
      repository.define_singleton_method(:with_worktree_lock) do |id, &block|
        cli.send(:state_repository).with_state_lock { |data| data.fetch("worktrees").delete(id) }
        original_lock.call(id, &block)
      end

      cli.send(:environment_lifecycle).worktree_remove(root)
      assert_empty cli.send(:state).fetch("worktrees")
    end
  end

  def test_switch_back_resumes_existing_environment_without_reset
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "main")
        out, = capture_io { cli.send(:environment_lifecycle).worktree_activate(root) }

        assert_includes out, "Resumed main"
        assert_includes manager.events, [:resume, "main"]
        refute_includes manager.events, [:reset, "main"]
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")

        cli.send(:environment_lifecycle).worktree_stop(root)
        manager.resume_result = false
        out, error = capture_io { cli.send(:environment_lifecycle).worktree_activate(root) }
        assert_includes error, "Could not resume main; recreating its environment."
        assert_includes out, "Started main"
        assert_includes manager.events, [:reset, "main"]
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")
        manager.resume_result = true
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")

        manager.status_result = "stopped"
        resumes_before = manager.events.count { |event| event == [:resume, "main"] }
        cli.send(:environment_lifecycle).worktree_activate(root)
        resumes_after = manager.events.count { |event| event == [:resume, "main"] }
        assert_equal resumes_before + 1, resumes_after
      end
    end
  end

  def test_renamed_branch_keeps_its_environment_until_the_new_name_is_deleted
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "switch", "--quiet", "main")
        cli.send(:environment_lifecycle).worktree_activate(root)

        old_oid = cli.send(:git_output, "rev-parse", "feature")
        assert system("git", "branch", "-m", "feature", "renamed")
        assert system("git", "switch", "--quiet", "renamed")
        assert system("git", "commit", "--allow-empty", "--quiet", "-m", "new work")
        assert system("git", "switch", "--quiet", "main")
        cli.start(["branch-deleted", "feature", old_oid])
        cli.start(["status"])
        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        assert environments.key?("renamed")
        refute environments.key?("feature")
        refute_includes manager.events, [:remove, "feature"]

        renamed_oid = cli.send(:git_output, "rev-parse", "renamed")
        assert system("git", "branch", "-D", "renamed", out: File::NULL)
        cli.start(["branch-deleted", "renamed", renamed_oid])
        cli.start(["status"])
        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        refute environments.key?("renamed")
        assert_includes manager.events, [:remove, "renamed"]
      end
    end
  end

  def test_deleted_branch_reconciliation_preserves_existing_ref_and_reports_git_failure
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        oid = cli.send(:git_output, "rev-parse", "main")
        cli.start(["branch-deleted", "main", oid])
        cli.start(["status"])
        assert cli.send(:state).fetch("worktrees").values.first.fetch("environments").key?("main")
        refute_includes manager.events, [:remove, "main"]

        cli.start(["branch-deleted", "main", oid])
        failed = Struct.new(:success?).new(false)
        Open3.stub(:capture2, ["", failed]) do
          assert_raises(Brunch::Errors::OperationError) { cli.send(:branch_reconciler).local_branch_refs }
        end
      end
    end
  end

  def test_branch_settlement_ignores_stale_workers_and_waits_for_the_original_git
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        oid = cli.send(:git_output, "rev-parse", "main")
        pending = { "oid" => oid, "git" => { "pid" => 123, "started" => "original" }, "token" => "current" }
        cli.send(:state_repository).with_state_lock { |data| data["deleted_branches"] = { "main" => pending } }

        cli.start(%w[branch-settled main stale])
        assert_equal pending, cli.send(:state).fetch("deleted_branches").fetch("main")

        Brunch::BranchSettlement.stub(:running?, true) do
          cli.start(["status"])
          assert_equal pending, cli.send(:state).fetch("deleted_branches").fetch("main")
        end
        waits = []
        Brunch::BranchSettlement.stub(:wait_for, ->(identity) { waits << identity }) do
          Brunch::BranchSettlement.stub(:running?, false) do
            cli.start(%w[branch-settled main current])
          end
        end
        assert_equal [pending.fetch("git")], waits
        assert_empty cli.send(:state).fetch("deleted_branches")
        refute_includes manager.events, [:remove, "main"]
        cli.start(%w[branch-settled main current])
      end
    end
  end

  def test_branch_settlement_keeps_newer_pending_event
    with_repo do |cli, root|
      Brunch::Managers.stub(:build, ManagerDouble.new) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        cli.send(:state_repository).with_state_lock { |data| data["deleted_branches"] = { "main" => "old-oid" } }
        cli.send(:git_repository).define_singleton_method(:local_branch_refs) do
          cli.send(:state_repository).with_state_lock { |data| data.fetch("deleted_branches")["main"] = "new-oid" }
          ["refs/heads/main"]
        end
        cli.send(:branch_reconciler).settle_deleted_branch("main")
        assert_equal "new-oid", cli.send(:state).fetch("deleted_branches").fetch("main")
      end
    end
  end

  def test_worker_rechecks_pending_event_after_git_exits
    with_repo do |cli, root|
      Brunch::Managers.stub(:build, ManagerDouble.new) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        pending = { "oid" => "oid", "git" => { "pid" => 123, "started" => "original" }, "token" => "current" }
        [nil, pending.merge("token" => "replacement")].each do |replacement|
          cli.send(:state_repository).with_state_lock { |data| (data["deleted_branches"] ||= {})["main"] = pending }
          Brunch::BranchSettlement.stub(:wait_for, lambda { |_identity|
            cli.send(:state_repository).with_state_lock do |data|
              if replacement
                data.fetch("deleted_branches")["main"] = replacement
              else
                data.fetch("deleted_branches").delete("main")
              end
            end
          }) do
            cli.start(%w[branch-settled main current])
          end
          actual = cli.send(:state).fetch("deleted_branches", {})["main"]
          replacement ? assert_equal(replacement, actual) : assert_nil(actual)
        end
      end
    end
  end

  def test_branch_deletion_keeps_pending_event_if_worker_cannot_start
    with_repo do |cli, root|
      Brunch::Managers.stub(:build, ManagerDouble.new) do
        previous = ENV.fetch("BRUNCH_BRANCH_DELETION_HOOK", nil)
        ENV["BRUNCH_BRANCH_DELETION_HOOK"] = "1"
        begin
          cli.send(:environment_lifecycle).worktree_activate(root)
          identity = { "pid" => 123, "started" => "original" }
          Brunch::BranchSettlement.stub(:git_ancestor, identity) do
            Brunch::BranchSettlement.stub(:spawn_worker, ->(*_args) { raise Errno::EAGAIN }) do
              _out, error = capture_io { cli.start(%w[branch-deleted main oid]) }
              assert_includes error, "Could not start branch cleanup worker"
            end
          end
          pending = cli.send(:state).fetch("deleted_branches").fetch("main")
          assert_equal "oid", pending.fetch("oid")
          assert_equal identity, pending.fetch("git")
          Brunch::BranchSettlement.stub(:git_ancestor, identity) do
            Brunch::BranchSettlement.stub(:spawn_worker, ->(*_args) { flunk "unexpected worker" }) do
              cli.start(%w[branch-deleted untracked oid])
            end
          end
          refute cli.send(:state).fetch("deleted_branches").key?("untracked")
        ensure
          previous ? ENV["BRUNCH_BRANCH_DELETION_HOOK"] = previous : ENV.delete("BRUNCH_BRANCH_DELETION_HOOK")
        end
      end
    end
  end

  def test_deleted_branch_stays_pending_when_reflog_is_unavailable
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        oid = cli.send(:git_output, "rev-parse", "main")
        cli.send(:branch_reconciler).rename_branch_environments("main", "old")
        cli.start(["branch-deleted", "old", oid])

        without_reflog { cli.start(["status"]) }
        assert_equal oid, cli.send(:state).fetch("deleted_branches").fetch("old")
        refute_includes manager.events, [:remove, "old"]
      end
    end
  end

  def test_missing_branch_without_reflog_keeps_its_environment
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        cli.send(:branch_reconciler).rename_branch_environments("main", "old")
        without_reflog { cli.start(["status"]) }

        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        assert environments.key?("old")
        refute_includes manager.events, [:remove, "old"]
      end
    end
  end

  def test_missing_branch_without_hook_is_removed_when_no_rename_is_known
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "switch", "--quiet", "main")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "branch", "-D", "feature", out: File::NULL)

        cli.start(["status"])
        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        refute environments.key?("feature")
        assert_includes manager.events, [:remove, "feature"]
      end
    end
  end

  def test_rename_without_deletion_hook_is_recovered_from_reflog
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "switch", "--quiet", "main")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "branch", "-m", "feature", "renamed")

        cli.start(["status"])
        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        assert environments.key?("renamed")
        refute environments.key?("feature")
        refute_includes manager.events, [:remove, "feature"]
      end
    end
  end

  def test_forced_rename_replaces_the_destination_environment_from_the_reflog
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "-c", "source")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "-c", "target")
        cli.send(:environment_lifecycle).worktree_activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "main")

        assert system("git", "-C", root, "branch", "-M", "source", "target")
        cli.start(["status"])

        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        assert environments.key?("target")
        refute environments.key?("source")
        assert_includes manager.events, [:remove, "target"]
      end
    end
  end

  def test_detached_environment_is_not_treated_as_a_deleted_branch
    with_repo do |cli, root|
      assert system("git", "checkout", "--detach", "--quiet", out: File::NULL)
      Brunch::Managers.stub(:build, ManagerDouble.new) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        cli.start(["status"])
        ref = cli.send(:state).fetch("worktrees").values.first.fetch("environments").keys.first
        assert ref.start_with?("detached-")
      end
    end
  end

  def test_branch_cleanup_preserves_state_when_removal_fails_and_clears_empty_worktree
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.start(%w[branch-deleted untracked oid])
        assert_empty cli.send(:state).fetch("deleted_branches", {})
        cli.send(:environment_lifecycle).worktree_activate(root)
        cli.send(:branch_reconciler).remove_branch_environments("other")
        manager.remove_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:branch_reconciler).remove_branch_environments("main") }
        assert cli.send(:state).fetch("worktrees").values.first.fetch("environments").key?("main")
        manager.remove_result = true
        cli.send(:branch_reconciler).remove_branch_environments("main")
        assert_empty cli.send(:state).fetch("worktrees")
      end
    end
  end

  def test_branch_reconciliation_ignores_worktree_removed_before_its_lock
    [[:rename_branch_environments, %w[main renamed]], [:remove_branch_environments, ["main"]]].each do |method, arguments|
      with_repo do |cli, root|
        Brunch::Managers.stub(:build, ManagerDouble.new) do
          cli.send(:environment_lifecycle).worktree_activate(root)
          repository = cli.send(:state_repository)
          cli.send(:branch_reconciler).send(:environment_store).define_singleton_method(:with_worktree_lock) do |_id, &operation|
            data = repository.read
            data.fetch("worktrees").clear
            repository.write(data)
            operation.call
          end
          cli.send(:branch_reconciler).send(method, *arguments)
          assert_empty cli.send(:state).fetch("worktrees")
        end
      end
    end
  end

  def test_rename_does_not_replace_an_existing_environment
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        cli.send(:branch_reconciler).rename_branch_environments("main", "renamed")
        record = cli.send(:state).fetch("worktrees").values.first
        assert_equal "renamed", record.fetch("current")
        assert_equal "renamed", record.fetch("environments").fetch("renamed").fetch("ref")

        data = cli.send(:state)
        record = data.fetch("worktrees").values.first
        record.fetch("environments")["main"] = record.fetch("environments").fetch("renamed").dup
        cli.send(:state_repository).write(data)
        cli.send(:branch_reconciler).rename_branch_environments("renamed", "main")
        record = cli.send(:state).fetch("worktrees").values.first
        assert record.fetch("environments").key?("renamed")
        assert record.fetch("environments").key?("main")
      end
    end
  end

  def test_forced_rename_does_not_remove_destination_if_source_environment_is_gone
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        cli.send(:branch_reconciler).rename_branch_environments("missing", "main", replace_existing: true)
        assert cli.send(:state).fetch("worktrees").values.first.fetch("environments").key?("main")
        refute_includes manager.events, [:remove, "main"]
      end
    end
  end

  def test_forced_rename_replaces_destination_when_source_environment_exists
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        cli.send(:branch_reconciler).rename_branch_environments("main", "source")
        data = cli.send(:state)
        record = data.fetch("worktrees").values.first
        record.fetch("environments")["target"] = record.fetch("environments").fetch("source").merge("ref" => "target")
        cli.send(:state_repository).write(data)

        cli.send(:branch_reconciler).rename_branch_environments("source", "target", replace_existing: true)

        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        assert_equal "target", environments.fetch("target").fetch("ref")
        refute environments.key?("source")
        assert_includes manager.events, [:remove, "target"]
      end
    end
  end

  def test_switch_stop_reset_stop_remove_and_move_failures_preserve_state
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        manager.stop_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_stop(root) }
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")
        assert system("git", "-C", root, "switch", "--quiet", "-c", "feature")
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root) }
        assert_equal "main", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("ref")

        assert system("git", "-C", root, "switch", "--quiet", "main")
        manager.stop_result = true
        manager.reset_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root, force: true) }
        manager.reset_result = true

        manager.remove_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_remove(root) }
        assert cli.send(:state).fetch("worktrees").key?(cli.send(:git_repository).worktree_identity(root))

        new_path = File.join(root, "moved")
        Dir.mkdir(new_path)
        manager.stop_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_move(root, new_path) }
        assert_equal root, cli.send(:state).fetch("worktrees").values.first.fetch("path")
      end
    end
  end

  def test_failed_real_command_stop_preserves_environment_for_retry
    with_repo do |cli, root|
      configuration = File.join(root, "brunch.yml")
      File.write(configuration, File.read(configuration).sub('stop: "true"', 'stop: "false"'))
      cli.send(:environment_lifecycle).worktree_activate(root)
      before = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      control = before.fetch("control")

      assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_activate(root, force: true) }
      assert_path_exists control
      assert_equal before, cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last

      assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).worktree_remove(root) }
      assert_path_exists control
      assert_equal before, cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
    end
  end

  def test_local_process_resume_persists_new_pid_and_stops_that_process
    with_repo do |cli, root|
      File.write(File.join(root, "brunch.yml"), "manager: local_process\ncommand: sleep 30\n")
      cli.send(:environment_lifecycle).worktree_activate(root)
      first = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      first_pid = first.fetch("pid")
      assert_equal "running", first.fetch("status")

      cli.send(:environment_lifecycle).worktree_stop(root)
      cli.send(:environment_lifecycle).worktree_activate(root)
      resumed = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      resumed_pid = resumed.fetch("pid")
      refute_equal first_pid, resumed_pid
      assert_equal "running", resumed.fetch("status")
      assert_equal "running", Brunch::Managers::LocalProcess.new(resumed.fetch("configuration")).status(resumed)

      cli.send(:environment_lifecycle).worktree_stop(root)
      stopped = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      assert_equal "stopped", stopped.fetch("status")
      refute Brunch::Managers::LocalProcess.new(stopped.fetch("configuration")).healthy?(stopped)
    ensure
      [first, resumed].compact.each do |entry|
        Brunch::Managers::LocalProcess.new(entry.fetch("configuration")).stop(entry)
      end
    end
  end

  def test_legacy_local_process_state_does_not_start_a_duplicate_process
    with_repo do |cli, root|
      File.write(File.join(root, "brunch.yml"), "manager: local_process\ncommand: sleep 30\n")
      cli.send(:environment_lifecycle).worktree_activate(root)
      original = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      cli.send(:state_repository).with_state_lock do |data|
        cli.send(:command_router).send(:current_worktree_entry, data).last.delete("process_started")
      end

      cli.send(:environment_lifecycle).worktree_activate(root)
      legacy = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      assert_equal original.fetch("pid"), legacy.fetch("pid")
      assert_equal "unknown", Brunch::Managers::LocalProcess.new(legacy.fetch("configuration")).status(legacy)
    ensure
      Brunch::Managers::LocalProcess.new(original.fetch("configuration")).stop(original) if original
    end
  end

  def test_worktree_list_failure_and_missing_stale_path
    with_repo do |cli, root|
      failure = Struct.new(:success?).new(false)
      Open3.stub(:capture2, ["", failure]) do
        assert_raises(Brunch::Errors::OperationError) { cli.send(:git_repository).worktree_paths }
      end
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).worktree_activate(root)
        data = cli.send(:state)
        stale = File.join(root, "removed-worktree")
        record = data.fetch("worktrees").delete(cli.send(:git_repository).worktree_identity(root))
        record["path"] = stale
        data.fetch("worktrees")["stale-id"] = record
        cli.send(:state_repository).write(data)
        out, = capture_io { cli.send(:environment_lifecycle).worktree_cleanup }
        assert_includes out, "Removed Brunch environments"
        assert_empty cli.send(:state).fetch("worktrees")
      end
    end
  end

  def test_cleanup_ignores_nonexistent_paths_in_git_worktree_list
    with_repo do |cli, root|
      missing = File.join(root, "gone")
      cli.send(:git_repository).define_singleton_method(:worktree_paths) { [root, missing] }
      cli.send(:environment_lifecycle).worktree_cleanup
      assert_empty cli.send(:state).fetch("worktrees", {})
    end
  end

  def test_ports_group_worktrees_and_dim_stopped_branches
    with_repo do |cli, root|
      id = cli.send(:git_repository).worktree_identity(root)
      other = File.join(root, "other")
      data = { "worktrees" => {
        id => { "path" => root, "current" => "main", "port" => 3000,
                "environments" => { "main" => { "ref" => "main", "port" => 3000, "status" => "running" },
                                    "older" => { "ref" => "older", "port" => 3000, "status" => "stopped" } } },
        "other" => { "path" => other, "current" => "feature", "port" => 3001,
                     "environments" => { "feature" => { "ref" => "feature", "port" => 3001, "status" => "running" } } },
        "empty" => { "path" => File.join(root, "empty"), "current" => nil, "port" => 3002,
                     "environments" => {} }
      } }
      cli.send(:state_repository).define_singleton_method(:read) { data }
      out, = Brunch::TerminalColor.stub(:color, ->(text, code) { "<#{code}>#{text}</#{code}>" }) do
        capture_io { cli.send(:command_router).send(:worktree_ports) }
      end
      assert_equal <<~OUTPUT, out
        <32>● #{root}</32>
          ├─ <32>● main</32>  3000
        <90>  └─ ○ older  3000</90>
        ○ #{other}
          └─ <32>● feature</32>  3001
      OUTPUT
    end
  end

  def test_ports_dim_stopped_current_branch
    with_repo do |cli, root|
      id = cli.send(:git_repository).worktree_identity(root)
      data = { "worktrees" => { id => { "path" => root, "current" => "main",
                                        "environments" => { "main" => { "port" => 3000, "status" => "stopped" } } } } }
      cli.send(:state_repository).define_singleton_method(:read) { data }
      out, = Brunch::TerminalColor.stub(:color, ->(text, code) { "<#{code}>#{text}</#{code}>" }) do
        capture_io { cli.send(:command_router).send(:worktree_ports) }
      end
      assert_equal "<32>● #{root}</32>\n<90>  └─ ○ main  3000</90>\n", out
    end
  end

  def test_watch_refreshes_the_list_until_interrupted
    with_repo do |cli, root|
      id = cli.send(:git_repository).worktree_identity(root)
      cli.send(:state_repository).define_singleton_method(:read) do
        { "worktrees" => {
          id => { "path" => root, "current" => "main",
                  "environments" => { "main" => { "port" => 3000, "status" => "running" } } }
        } }
      end
      cli.send(:command_router).define_singleton_method(:sleep) { |_seconds| raise Interrupt }
      output = StringIO.new
      output.define_singleton_method(:tty?) { true }
      previous_stdout = $stdout
      $stdout = output
      cli.send(:command_router).send(:worktree_watch)

      assert_includes output.string, "\e[2J\e[H"
      assert_includes output.string, "● main"
      assert_includes output.string, "Refreshing every second. Press Ctrl-C to stop."
      assert_includes output.string, "Stopped watching."
    ensure
      $stdout = previous_stdout
    end
  end

  def test_watch_requires_an_interactive_terminal
    with_repo do |cli, _root|
      output = StringIO.new
      previous_stdout = $stdout
      $stdout = output

      error = assert_raises(Brunch::CLI::OperationError) { cli.send(:command_router).send(:worktree_watch) }
      assert_equal "brunch watch requires an interactive terminal.", error.message
    ensure
      $stdout = previous_stdout
    end
  end
end
