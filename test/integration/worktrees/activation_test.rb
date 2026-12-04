# frozen_string_literal: true

require_relative "../../support/worktree_contract_support"

class WorktreeActivationTest < WorktreeContractSupport
  def test_worktree_port_probe_runs_outside_global_lock_and_retries_new_reservation
    with_repo do |cli, root|
      repository = cli.send(:state_repository)
      manager = ManagerDouble.new
      state_lock = File.join(File.dirname(repository.path), "lock")
      lock_available = nil
      first_probe = true
      manager.define_singleton_method(:port_available?) do |port, **_options|
        File.open(state_lock, "w") do |lock|
          lock_available = lock.flock(File::LOCK_EX | File::LOCK_NB)
          lock.flock(File::LOCK_UN) if lock_available
        end
        if first_probe
          first_probe = false
          repository.with_state_lock do |data|
            data.fetch("worktrees")["other"] = { "path" => "/other", "port" => port, "environments" => {} }
          end
        end
        true
      end

      Brunch::Managers.stub(:build, manager) { cli.send(:environment_lifecycle).activate(root) }
      assert lock_available
      records = repository.read.fetch("worktrees")
      assert_equal 3000, records.fetch("other").fetch("port")
      assert_equal 3001, records.values.find { |record| record.fetch("path") == root }.fetch("port")

      repository.with_state_lock do |data|
        data.fetch("worktrees")["third"] = { "path" => "/third", "port" => 3001, "environments" => {} }
      end
      id = cli.send(:git_repository).worktree_identity(root)
      activation = Struct.new(:id, :path, :ref, :manager, :config).new(id, root, "main", manager, "preferred_port" => 3000)
      error = assert_raises(Brunch::Errors::OperationError) { cli.send(:activation_store).reserve(activation) }
      assert_includes error.message, "already reserved"
    end
  end

  def test_worktree_event_ignores_absent_directories_and_activates_existing_ones
    with_repo do |cli, root|
      calls = []
      cli.send(:environment_lifecycle).define_singleton_method(:activate) { |*_args| calls << :activate }
      cli.send(:environment_lifecycle).define_singleton_method(:repair) { |*_args| calls << :repair }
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
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root) }
      end
      manager = Brunch::Managers::DockerCompose.new({})
      manager.define_singleton_method(:available?) { true }
      manager.define_singleton_method(:port_available?) { |_port, **_options| true }
      Brunch::Managers.stub(:build, manager) do
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root) }
      end
      assert_empty(cli.send(:state).fetch("worktrees").values.flat_map { |record| record.fetch("environments").values })
    end
  end

  def test_interrupted_create_and_start_can_be_retried
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        manager.create_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root) }
        _record, entry = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state))
        assert_equal "starting", entry.fetch("status")

        manager.create_result = true
        manager.start_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root) }
        manager.start_result = true
        out, = capture_io { cli.send(:environment_lifecycle).activate(root) }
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
        error = assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root) }
        assert_equal "Could not prepare environment for #{root}.", error.message
        record = cli.send(:state).fetch("worktrees").values.first
        assert_empty record.fetch("environments")

        manager.prepare_result = true
        cli.send(:environment_lifecycle).activate(root)
        entry = cli.send(:state).fetch("worktrees").values.first.fetch("environments").values.first
        assert_equal "running", entry.fetch("status")
      end
    end
  end

  def test_remove_tolerates_record_disappearing_before_worktree_lock
    with_repo do |cli, root|
      cli.send(:environment_lifecycle).activate(root)
      repository = cli.send(:state_repository)
      original_lock = repository.method(:with_worktree_lock)
      repository.define_singleton_method(:with_worktree_lock) do |id, &block|
        cli.send(:state_repository).with_state_lock { |data| data.fetch("worktrees").delete(id) }
        original_lock.call(id, &block)
      end

      cli.send(:environment_lifecycle).remove(root)
      assert_empty cli.send(:state).fetch("worktrees")
    end
  end

  def test_switch_back_resumes_existing_environment_without_reset
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "main")
        out, = capture_io { cli.send(:environment_lifecycle).activate(root) }

        assert_includes out, "Resumed main"
        assert_includes manager.events, [:resume, "main"]
        refute_includes manager.events, [:reset, "main"]
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")

        cli.send(:environment_lifecycle).stop(root)
        manager.resume_result = false
        out, error = capture_io { cli.send(:environment_lifecycle).activate(root) }
        assert_includes error, "Could not resume main; recreating its environment."
        assert_includes out, "Started main"
        assert_includes manager.events, [:reset, "main"]
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")
        manager.resume_result = true
        cli.send(:environment_lifecycle).activate(root)
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")

        manager.status_result = "stopped"
        resumes_before = manager.events.count { |event| event == [:resume, "main"] }
        cli.send(:environment_lifecycle).activate(root)
        resumes_after = manager.events.count { |event| event == [:resume, "main"] }
        assert_equal resumes_before + 1, resumes_after
      end
    end
  end

  def test_unknown_or_unavailable_status_does_not_restart_an_existing_environment
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        starts = manager.events.count { |event| event == [:start, "main"] }

        manager.status_result = "unknown"
        assert_equal 0, cli.start(["activate"])
        assert_equal starts, manager.events.count([:start, "main"])

        manager.status_result = "unavailable"
        _output, error = capture_io { assert_equal 1, cli.start(["activate"]) }
        assert_includes error, "manager status is unavailable"
        assert_equal starts, manager.events.count([:start, "main"])
      end
    end
  end

  def test_interrupted_running_checkpoint_is_recovered_without_restart
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        cli.send(:state_repository).with_state_lock do |data|
          data.fetch("worktrees").values.first.fetch("environments").fetch("main")["status"] = "starting"
        end
        starts = manager.events.count { |event| event == [:start, "main"] }

        assert_equal 0, cli.start(["activate"])
        starts_after = manager.events.count { |event| event == [:start, "main"] }
        assert_equal starts, starts_after
        entry = cli.send(:state).fetch("worktrees").values.first.fetch("environments").fetch("main")
        assert_equal "running", entry.fetch("status")
      end
    end
  end
end
