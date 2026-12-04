# frozen_string_literal: true

require_relative "../../support/worktree_contract_support"

class WorktreeMaintenanceTest < WorktreeContractSupport
  def test_move_checkpoints_each_stopped_environment_before_the_next_stop
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        lifecycle = cli.send(:environment_lifecycle)
        lifecycle.activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "-c", "feature")
        lifecycle.activate(root)
        cli.send(:state_repository).with_state_lock do |data|
          data.fetch("worktrees").values.first.fetch("environments").fetch("main")["status"] = "running"
        end
        initial_main_stops = manager.events.count([:stop, "main"])
        destination = File.join(root, "moved")
        Dir.mkdir(destination)
        failed_once = false
        manager.define_singleton_method(:stop) do |entry|
          events << [:stop, entry.fetch("ref")]
          if entry.fetch("ref") == "feature" && !failed_once
            failed_once = true
            false
          else
            true
          end
        end
        activator = cli.send(:worktree_activator)
        activator.stub(:activate, true) do
          assert_raises(Brunch::Errors::OperationError) { lifecycle.move(root, destination) }
          record = cli.send(:state).fetch("worktrees").values.first
          assert_equal "stopped", record.fetch("environments").fetch("main").fetch("status")
          assert_equal "running", record.fetch("environments").fetch("feature").fetch("status")
          assert_equal root, record.fetch("path")

          lifecycle.move(root, destination)
          moved = cli.send(:state).fetch("worktrees").values.first
          assert_equal destination, moved.fetch("path")
          statuses = moved.fetch("environments").values.map { |entry| entry.fetch("status") }
          assert_equal %w[stopped stopped], statuses
          assert_equal initial_main_stops + 1, manager.events.count([:stop, "main"])
          assert_equal 2, manager.events.count([:stop, "feature"])
        end
      end
    end
  end

  def test_stop_runs_manager_outside_global_state_lock
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        repository = cli.send(:state_repository)
        state_lock = File.join(File.dirname(repository.path), "lock")
        lock_available = nil
        original_stop = manager.method(:stop)
        manager.define_singleton_method(:stop) do |entry|
          File.open(state_lock, "w") do |lock|
            lock_available = lock.flock(File::LOCK_EX | File::LOCK_NB)
            lock.flock(File::LOCK_UN) if lock_available
          end
          original_stop.call(entry)
        end

        cli.send(:environment_lifecycle).stop(root)
        assert lock_available
        _record, entry = repository.current_worktree_entry(cli.send(:git_repository).worktree_identity(root))
        assert_equal "stopped", entry.fetch("status")
      end
    end
  end

  def test_switch_stop_reset_stop_remove_and_move_failures_preserve_state
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        manager.stop_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).stop(root) }
        assert_equal "running", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("status")
        assert system("git", "-C", root, "switch", "--quiet", "-c", "feature")
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root) }
        assert_equal "main", cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last.fetch("ref")

        assert system("git", "-C", root, "switch", "--quiet", "main")
        manager.stop_result = true
        manager.reset_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root, force: true) }
        manager.reset_result = true

        manager.remove_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).remove(root) }
        assert cli.send(:state).fetch("worktrees").key?(cli.send(:git_repository).worktree_identity(root))

        new_path = File.join(root, "moved")
        Dir.mkdir(new_path)
        manager.stop_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).move(root, new_path) }
        assert_equal root, cli.send(:state).fetch("worktrees").values.first.fetch("path")
      end
    end
  end

  def test_failed_real_command_stop_preserves_environment_for_retry
    with_repo do |cli, root|
      configuration = File.join(root, "brunch.yml")
      File.write(configuration, File.read(configuration).sub('stop: "true"', 'stop: "false"'))
      cli.send(:environment_lifecycle).activate(root)
      before = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      control = before.fetch("control")

      assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).activate(root, force: true) }
      assert_path_exists control
      assert_equal before, cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last

      assert_raises(Brunch::Errors::OperationError) { cli.send(:environment_lifecycle).remove(root) }
      assert_path_exists control
      assert_equal before, cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
    end
  end

  def test_local_process_resume_persists_new_pid_and_stops_that_process
    with_repo do |cli, root|
      File.write(File.join(root, "brunch.yml"), "manager: local_process\ncommand: sleep 30\n")
      cli.send(:environment_lifecycle).activate(root)
      first = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      first_pid = first.fetch("pid")
      assert_equal "running", first.fetch("status")

      cli.send(:environment_lifecycle).stop(root)
      cli.send(:environment_lifecycle).activate(root)
      resumed = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      resumed_pid = resumed.fetch("pid")
      refute_equal first_pid, resumed_pid
      assert_equal "running", resumed.fetch("status")
      assert_equal "running", Brunch::Managers::LocalProcess.new(resumed.fetch("configuration")).status(resumed)

      cli.send(:environment_lifecycle).stop(root)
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
      cli.send(:environment_lifecycle).activate(root)
      original = cli.send(:command_router).send(:current_worktree_entry, cli.send(:state)).last
      cli.send(:state_repository).with_state_lock do |data|
        cli.send(:command_router).send(:current_worktree_entry, data).last.delete("process_started")
      end

      cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
        data = cli.send(:state)
        stale = File.join(root, "removed-worktree")
        record = data.fetch("worktrees").delete(cli.send(:git_repository).worktree_identity(root))
        record["path"] = stale
        data.fetch("worktrees")["stale-id"] = record
        cli.send(:state_repository).write(data)
        out, = capture_io { cli.send(:environment_lifecycle).cleanup }
        assert_includes out, "Removed Brunch environments"
        assert_empty cli.send(:state).fetch("worktrees")
      end
    end
  end

  def test_cleanup_ignores_nonexistent_paths_in_git_worktree_list
    with_repo do |cli, root|
      missing = File.join(root, "gone")
      cli.send(:git_repository).define_singleton_method(:worktree_paths) { [root, missing] }
      cli.send(:environment_lifecycle).cleanup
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
