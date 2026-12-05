# frozen_string_literal: true

require_relative "../../support/worktree_contract_support"

class WorktreePortsTest < WorktreeContractSupport
  def test_auto_ports_resolves_worktree_identity_outside_global_state_lock
    with_repo do |cli, root|
      repository = cli.send(:state_repository)
      git_repository = cli.send(:git_repository)
      id = git_repository.worktree_identity(root)
      repository.with_state_lock do |data|
        data.fetch("worktrees")[id] = { "path" => root, "port" => 3000, "environments" => {} }
      end
      state_lock = File.join(File.dirname(repository.path), "lock")
      lock_available = nil
      original_identity = git_repository.method(:worktree_identity)
      git_repository.define_singleton_method(:worktree_identity) do |path|
        File.open(state_lock, "w") do |lock|
          lock_available = lock.flock(File::LOCK_EX | File::LOCK_NB)
          lock.flock(File::LOCK_UN) if lock_available
        end
        original_identity.call(path)
      end
      entry = { "compose_file" => "compose.yaml", "control" => File.join(root, "control"),
                "project" => "project", "snapshot" => root, "port" => 3000, "ref" => "main" }
      manager = ManagerDouble.new
      manager.define_singleton_method(:render_compose) { |_entry| ["services: {}\n", nil] }

      cli.send(:compose_renderer).render(root, entry, manager)
      assert lock_available
    end
  end

  def test_auto_ports_uses_observed_status_for_a_stale_running_environment
    with_repo do |cli, root|
      listener = TCPServer.new("127.0.0.1", 0)
      occupied = listener.addr[1]
      id = cli.send(:git_repository).worktree_identity(root)
      mapping = { "service" => "web", "target" => 3000, "protocol" => "tcp", "host_ip" => "127.0.0.1",
                  "published" => occupied, "host" => occupied }
      record = { "path" => root, "port" => occupied, "ports" => [mapping], "current" => "main",
                 "environments" => { "main" => { "ref" => "main", "status" => "running",
                                                 "snapshot" => root, "project" => "project", "port" => occupied,
                                                 "configuration" => { "manager" => "docker_compose" } } } }
      repository = cli.send(:state_repository)
      refute cli.send(:compose_renderer).send(:active_environment?, id)
      repository.with_state_lock { |data| data.fetch("worktrees")[id] = record }
      manager = ManagerDouble.new
      manager.define_singleton_method(:render_compose) do |_entry|
        ["services:\n  web:\n    ports:\n      - '127.0.0.1:#{occupied}:3000'\n", nil]
      end
      probe = Brunch::Managers::Base.new({})
      manager.define_singleton_method(:port_available?) do |port, **options|
        probe.port_available?(port, **options)
      end
      entry = { "compose_file" => "compose.yaml", "control" => File.join(root, "control"),
                "project" => "project", "snapshot" => root, "port" => occupied, "ref" => "main" }
      lock_available = nil
      state_lock = File.join(File.dirname(repository.path), "lock")
      manager.define_singleton_method(:status) do |_existing|
        File.open(state_lock, "w") do |lock|
          lock_available = lock.flock(File::LOCK_EX | File::LOCK_NB)
          lock.flock(File::LOCK_UN) if lock_available
        end
        status_result
      end

      Brunch::Managers.stub(:build, manager) do
        manager.status_result = "stopped"
        rendered = cli.send(:compose_renderer).render(root, entry, manager)
        refute_equal occupied, rendered.fetch("ports").first.fetch("host")
        assert lock_available

        repository.with_state_lock do |data|
          data.fetch("worktrees").fetch(id).update("port" => occupied, "ports" => [mapping])
        end
        manager.status_result = "running"
        rendered = cli.send(:compose_renderer).render(root, entry, manager)
        assert_equal occupied, rendered.fetch("ports").first.fetch("host")
      end
    ensure
      listener&.close
    end
  end

  def test_auto_ports_retries_when_another_worktree_claims_the_candidate
    with_repo do |cli, root|
      repository = cli.send(:state_repository)
      id = cli.send(:git_repository).worktree_identity(root)
      repository.with_state_lock do |data|
        data.fetch("worktrees")[id] = { "path" => root, "port" => 3000, "ports" => [], "environments" => {} }
      end
      manager = ManagerDouble.new
      manager.define_singleton_method(:render_compose) do |_entry|
        ["services:\n  web:\n    ports:\n      - '3000:3000'\n", nil]
      end
      lock_available = nil
      state_lock = File.join(File.dirname(repository.path), "lock")
      manager.define_singleton_method(:port_available?) do |_port, **_options|
        File.open(state_lock, "w") do |lock|
          lock_available = lock.flock(File::LOCK_EX | File::LOCK_NB)
          lock.flock(File::LOCK_UN) if lock_available
        end
        true
      end
      allocator = cli.send(:port_allocator)
      original_reserve = allocator.method(:reserve_compose_ports)
      attempts = 0
      allocator.define_singleton_method(:reserve_compose_ports) do |reservation|
        assignments = original_reserve.call(reservation)
        if attempts.zero?
          repository.with_state_lock do |data|
            data.fetch("worktrees")["other"] = { "path" => "/other", "port" => assignments.first.fetch("host"),
                                                 "environments" => {} }
          end
        end
        attempts += 1
        assignments
      end
      entry = { "compose_file" => "compose.yaml", "control" => File.join(root, "control"),
                "project" => "project", "snapshot" => root, "port" => 3000, "ref" => "main" }

      rendered = cli.send(:compose_renderer).render(root, entry, manager)
      assert_equal 2, attempts
      assert lock_available
      assert_equal 3001, rendered.fetch("ports").first.fetch("host")
      state = repository.read.fetch("worktrees")
      assert_equal 3000, state.fetch("other").fetch("port")
      assert_equal 3001, state.fetch(id).fetch("port")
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
        cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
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
      assert_equal 1, data.fetch("worktrees").fetch("current").fetch("ports").length
    end
  end

  def test_auto_ports_reassigns_a_saved_host_occupied_by_an_external_process
    with_repo do |_cli, _root|
      listener = TCPServer.new("127.0.0.1", 0)
      occupied = listener.addr[1]
      mapping = { "service" => "web", "target" => 3000, "protocol" => "tcp", "host_ip" => "127.0.0.1",
                  "published" => occupied }
      record = { "port" => occupied, "ports" => [mapping.merge("host" => occupied)] }
      data = { "worktrees" => { "current" => record } }
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data,
                                                       manager: Brunch::Managers::Base.new({}), mappings: [mapping])

      assignment = Brunch::PortAllocator.new.reserve_compose_ports(request).fetch(0)
      refute_equal occupied, assignment.fetch("host")
      assert_equal occupied, record.fetch("port")
      assert_equal [mapping.merge("host" => occupied)], record.fetch("ports")
    ensure
      listener&.close
    end
  end

  def test_auto_ports_preserves_a_saved_host_for_an_active_environment
    with_repo do |_cli, _root|
      listener = TCPServer.new("127.0.0.1", 0)
      occupied = listener.addr[1]
      mapping = { "service" => "web", "target" => 3000, "protocol" => "tcp", "host_ip" => "127.0.0.1",
                  "published" => occupied }
      record = { "port" => occupied, "ports" => [mapping.merge("host" => occupied)],
                 "environments" => { "main" => { "status" => "running" } } }
      data = { "worktrees" => { "current" => record } }
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data,
                                                       manager: Brunch::Managers::Base.new({}), mappings: [mapping])

      assert_equal occupied, Brunch::PortAllocator.new.reserve_compose_ports(request).first.fetch("host")
    ensure
      listener&.close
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
      request = Brunch::PortAllocator::Reservation.new(id: "current", data: data, manager: manager, mappings: mappings.reverse)
      reordered = Brunch::PortAllocator.new.reserve_compose_ports(request)
      assert_equal([8081, 8080], reordered.map { |mapping| mapping.fetch("host") })
      assert_empty data.fetch("worktrees").fetch("current").fetch("ports")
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
      reassigned = Brunch::PortAllocator.new.reserve_compose_ports(request.with_snapshot(data))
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
      port_entry = entry.merge("source_type" => "worktree", "control" => File.join(root, ".git", "brunch", "controls", "project"),
                               "configuration" => {}, "status" => "running",
                               "ports" => [{ "service" => "mail", "target" => 8025, "protocol" => "tcp", "host" => 8025 }])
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
end
