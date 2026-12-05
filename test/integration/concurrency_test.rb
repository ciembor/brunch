# frozen_string_literal: true

require_relative "../test_helper"
require "json"
require "tmpdir"
require "timeout"
require_relative "../../lib/brunch"

class WorktreeConcurrencyTest < Minitest::Test
  CHILD = <<~RUBY
    require "brunch"
    root, operation, stage = ARGV
    barrier = lambda do
      STDOUT.write("ready")
      STDOUT.flush
      STDIN.read(1)
    end
    if %w[port starting].include?(stage)
      hook = Module.new do
        define_method(:with_state_lock) do |&block|
          result = super(&block)
          unless @test_paused
            records = @state_repository.read.fetch("worktrees", {}).values
            ready = if stage == "port"
                      records.any? { |record| record["port"] && record.fetch("environments").empty? }
                    else
                      records.any? { |record| record.fetch("environments").values.any? { |entry| entry["status"] == "starting" } }
                    end
            if ready
              @test_paused = true
              barrier.call
            end
          end
          result
        end
      end
      Brunch::WorktreeActivationStore.prepend(hook)
    elsif stage == "launched"
      hook = Module.new do
        define_method(:start) do |entry, &checkpoint|
          result = super(entry, &checkpoint)
          barrier.call
          result
        end
      end
      Brunch::Managers::LocalProcess.prepend(hook)
    elsif stage == "spawned"
      hook = Module.new do
        define_method(:spawn) do |*arguments, **options|
          pid = super(*arguments, **options)
          File.write(File.join(root, "spawned.pid"), pid)
          barrier.call
          pid
        end
      end
      Process.singleton_class.prepend(hook)
    elsif stage == "pid_saved"
      hook = Module.new do
        define_method(:record_identity) do |pid|
          result = super(pid)
          File.write(File.join(root, "spawned.pid"), pid)
          barrier.call
          result
        end
      end
      Brunch::Managers::LocalProcess::Launcher.prepend(hook)
    elsif stage == "checkpoint"
      hook = Module.new do
        define_method(:checkpoint) do |id, ref, entry|
          result = super(id, ref, entry)
          barrier.call
          result
        end
      end
      Brunch::WorktreeActivationStore.prepend(hook)
    elsif stage == "remove"
      hook = Module.new do
        define_method(:remove) do |entry|
          barrier.call
          super(entry)
        end
      end
      Brunch::Managers::Command.prepend(hook)
    elsif stage == "removed_checkpoint"
      hook = Module.new do
        define_method(:remove_environment) do |id, ref, entry|
          result = super(id, ref, entry)
          barrier.call unless @test_paused
          @test_paused = true
          result
        end
      end
      Brunch::Worktrees::Maintenance.prepend(hook)
    elsif stage == "moved_checkpoint"
      hook = Module.new do
        define_method(:stop_for_move) do |move, ref, entry|
          result = super(move, ref, entry)
          barrier.call
          result
        end
      end
      Brunch::Worktrees::Maintenance.prepend(hook)
    elsif stage == "stopped"
      hook = Module.new do
        define_method(:stop) do |entry|
          result = super(entry)
          barrier.call
          result
        end
      end
      Brunch::Managers::LocalProcess.prepend(hook)
    elsif stage == "reset_done"
      hook = Module.new do
        define_method(:reset) do |entry|
          result = super(entry)
          barrier.call
          result
        end
      end
      Brunch::Managers::LocalProcess.prepend(hook)
    elsif stage == "slow_stop"
      hook = Module.new do
        define_method(:stop) do |entry|
          barrier.call
          super(entry)
        end
      end
      Brunch::Managers::Command.prepend(hook)
    elsif stage == "before_lock"
      hook = Module.new do
        define_method(:with_worktree_lock) do |id, &block|
          barrier.call
          super(id, &block)
        end
      end
      Brunch::StateRepository.prepend(hook)
    end
    Dir.chdir(root) do
      cli = Brunch::CLI.new
      case operation
      when "remove" then cli.send(:environment_lifecycle).remove(root)
      when "stop" then cli.send(:environment_lifecycle).stop(root)
      when "move" then cli.send(:environment_lifecycle).move(ARGV.fetch(3), ARGV.fetch(4))
      when "restart" then cli.send(:environment_lifecycle).activate(root, force: true)
      else cli.send(:environment_lifecycle).activate(root)
      end
    end
  RUBY

  def test_activation_and_removal_of_same_worktree_are_serialized
    with_repo do |root|
      first = spawn_child(root, "activate", "starting")
      begin
        wait_for_barrier(first)
        second = spawn_child(root, "remove", "before_lock")
        wait_for_barrier(second)
        release(second)
        release(first)
        assert_child_success(first)
        assert_child_success(second)
        assert_empty state(root).fetch("worktrees")
        assert_equal 0, run_brunch(root, "activate")
        assert_equal "running", current_entry(root).fetch("status")
      ensure
        finish_child(first)
        finish_child(second) if second
      end
    end
  end

  def test_two_simultaneous_removals_succeed
    with_repo do |root|
      assert_equal 0, run_brunch(root, "activate")
      first = spawn_child(root, "remove", "remove")
      begin
        wait_for_barrier(first)
        second = spawn_child(root, "remove", "before_lock")
        wait_for_barrier(second)
        release(second)
        release(first)
        assert_child_success(first)
        assert_child_success(second)
        assert_empty state(root).fetch("worktrees")
      ensure
        finish_child(first)
        finish_child(second) if second
      end
    end
  end

  def test_sigkill_at_each_activation_checkpoint_can_be_recovered
    %w[port starting launched].each do |stage|
      with_repo(manager: "local_process", command: "printf x >> starts; exec sleep 30") do |root|
        child = spawn_child(root, "activate", stage)
        begin
          wait_for_barrier(child)
          interrupted = state(root)
          first_pid = current_entry(root)["pid"] if stage == "launched"
          assert first_pid if stage == "launched"
          Process.kill("KILL", child.fetch(:pid))
          assert_child_killed(child)
          assert_equal 0, run_brunch(root, "activate")
          recovered = current_entry(root)
          assert_equal "running", recovered.fetch("status")
          assert_equal interrupted.fetch("worktrees").values.first.fetch("port"), recovered.fetch("port")
          if first_pid
            assert_equal first_pid, recovered.fetch("pid")
            old_entry = interrupted.fetch("worktrees").values.first.fetch("environments").values.first
            assert_equal "running", Brunch::Managers::LocalProcess.new(recovered.fetch("configuration")).status(old_entry)
          end
          assert_equal 1, File.read(File.join(root, "starts")).size if stage == "launched"
        ensure
          finish_child(child)
          record = state(root).fetch("worktrees", {}).values.first
          entry = record.fetch("environments", {}).values.first if record
          Brunch::Managers::LocalProcess.new(entry.fetch("configuration")).stop(entry) if entry
        end
      end
    end
  end

  def test_sigkill_before_process_release_never_runs_uncheckpointed_command
    %w[spawned pid_saved checkpoint].each do |stage|
      with_repo(manager: "local_process", command: "printf x >> starts; exec sleep 30") do |root|
        child = spawn_child(root, "activate", stage)
        begin
          wait_for_barrier(child)
          refute_path_exists File.join(root, "starts")
          pid = if stage == "spawned"
                  File.read(File.join(root, "spawned.pid")).to_i
                else
                  current_entry(root)["pid"] || File.read(File.join(root, "spawned.pid")).to_i
                end
          Process.kill("KILL", child.fetch(:pid))
          assert_child_killed(child)
          Timeout.timeout(3) { sleep 0.02 while Brunch::ProcessInspector.live_group?(pid) }
          refute_path_exists File.join(root, "starts")
          assert_equal 0, run_brunch(root, "activate")
          Timeout.timeout(3) { sleep 0.02 until File.exist?(File.join(root, "starts")) }
          assert_equal "x", File.read(File.join(root, "starts"))
        ensure
          finish_child(child)
          entry = current_entry(root)
          Brunch::Managers::LocalProcess.new(entry.fetch("configuration")).stop(entry)
        end
      end
    end
  end

  def test_sigkill_after_manager_stop_can_be_recovered
    with_repo(manager: "local_process", command: "printf x >> starts; exec sleep 30") do |root|
      assert_equal 0, run_brunch(root, "activate")
      original = current_entry(root)
      child = spawn_child(root, "stop", "stopped")
      begin
        wait_for_barrier(child)
        assert_equal "running", current_entry(root).fetch("status")
        assert_equal "stopped", Brunch::Managers::LocalProcess.new(original.fetch("configuration")).status(original)
        Process.kill("KILL", child.fetch(:pid))
        assert_child_killed(child)

        assert_equal 0, run_brunch(root, "activate")
        recovered = current_entry(root)
        refute_equal original.fetch("pid"), recovered.fetch("pid")
        assert_equal "running", recovered.fetch("status")
        Timeout.timeout(2) { sleep 0.01 until File.read(File.join(root, "starts")).size == 2 }
        assert_equal 2, File.read(File.join(root, "starts")).size
      ensure
        finish_child(child)
        entry = current_entry(root)
        Brunch::Managers::LocalProcess.new(entry.fetch("configuration")).stop(entry)
      end
    end
  end

  def test_sigkill_after_restart_reset_can_be_recovered
    with_repo(manager: "local_process", command: "printf x >> starts; exec sleep 30") do |root|
      assert_equal 0, run_brunch(root, "activate")
      original = current_entry(root)
      child = spawn_child(root, "restart", "reset_done")
      begin
        wait_for_barrier(child)
        assert_equal "running", current_entry(root).fetch("status")
        assert_equal "stopped", Brunch::Managers::LocalProcess.new(original.fetch("configuration")).status(original)
        Process.kill("KILL", child.fetch(:pid))
        assert_child_killed(child)

        assert_equal 0, run_brunch(root, "restart")
        recovered = current_entry(root)
        refute_equal original.fetch("pid"), recovered.fetch("pid")
        assert_equal "running", recovered.fetch("status")
        Timeout.timeout(2) { sleep 0.01 until File.read(File.join(root, "starts")).size == 2 }
      ensure
        finish_child(child)
        entry = current_entry(root)
        Brunch::Managers::LocalProcess.new(entry.fetch("configuration")).stop(entry)
      end
    end
  end

  def test_slow_stop_does_not_block_an_independent_worktree
    with_repo do |root|
      Dir.mktmpdir("brunch-other-worktree") do |directory|
        other = File.join(directory, "other")
        assert system("git", "-C", root, "worktree", "add", "--quiet", "-b", "feature", other)
        assert_equal 0, run_brunch(root, "activate")
        child = spawn_child(root, "stop", "slow_stop")
        released = false
        begin
          wait_for_barrier(child)
          assert_equal 0, Timeout.timeout(8) { run_brunch(other, "activate") }
          assert_equal 2, state(root).fetch("worktrees").size
          release(child)
          released = true
          assert_child_success(child)
          root_record = state(root).fetch("worktrees").values.find { |record| record.fetch("path") == File.realpath(root) }
          assert_equal "stopped", root_record.fetch("environments").fetch("main").fetch("status")
        ensure
          release(child) unless released
          finish_child(child)
        end
      end
    end
  end

  def test_retry_after_partial_removal_only_removes_remaining_environment
    remove = "if [ \"$BRUNCH_REF\" = feature ] && [ ! -e .failed ]; then touch .failed; exit 1; fi; " \
             "printf '%s\\n' \"$BRUNCH_REF\" >> removed"
    with_repo(remove: remove) do |root|
      assert_equal 0, run_brunch(root, "activate")
      assert system("git", "-C", root, "switch", "--quiet", "-c", "feature")
      assert_equal 0, run_brunch(root, "activate")
      cli = Brunch::CLI.new
      assert_raises(Brunch::Errors::OperationError) { Dir.chdir(root) { cli.send(:environment_lifecycle).remove(root) } }
      assert_equal ["feature"], state(root).fetch("worktrees").values.first.fetch("environments").keys
      Dir.chdir(root) { cli.send(:environment_lifecycle).remove(root) }
      assert_empty state(root).fetch("worktrees")
      assert_equal %w[main feature], File.readlines(File.join(root, "removed"), chomp: true)
    end
  end

  def test_sigkill_after_first_removal_checkpoint_skips_completed_environment
    remove = "printf '%s\\n' \"$BRUNCH_REF\" >> removed"
    with_repo(remove: remove) do |root|
      assert_equal 0, run_brunch(root, "activate")
      assert system("git", "-C", root, "switch", "--quiet", "-c", "feature")
      assert_equal 0, run_brunch(root, "activate")
      child = spawn_child(root, "remove", "removed_checkpoint")
      begin
        wait_for_barrier(child)
        assert_equal ["feature"], state(root).fetch("worktrees").values.first.fetch("environments").keys
        Process.kill("KILL", child.fetch(:pid))
        assert_child_killed(child)

        Dir.chdir(root) { Brunch::CLI.new.send(:environment_lifecycle).remove(root) }
        assert_empty state(root).fetch("worktrees")
        assert_equal %w[main feature], File.readlines(File.join(root, "removed"), chomp: true)
      ensure
        finish_child(child)
      end
    end
  end

  def test_sigkill_after_move_stop_checkpoint_can_be_recovered
    with_repo(manager: "local_process", command: "exec sleep 30") do |root|
      Dir.mktmpdir("brunch-move") do |directory|
        original_path = File.join(directory, "feature")
        assert system("git", "-C", root, "worktree", "add", "--quiet", "-b", "feature", original_path)
        original_path = File.realpath(original_path)
        moved_path = File.join(File.realpath(directory), "moved")
        assert_equal 0, run_brunch(original_path, "activate")
        assert system("git", "-C", root, "worktree", "move", original_path, moved_path)

        child = spawn_child(root, "move", "moved_checkpoint", original_path, moved_path)
        begin
          wait_for_barrier(child)
          record = state(root).fetch("worktrees").values.find { |item| item.fetch("path") == original_path }
          assert_equal "stopped", record.fetch("environments").fetch("feature").fetch("status")
          Process.kill("KILL", child.fetch(:pid))
          assert_child_killed(child)

          Dir.chdir(root) { Brunch::CLI.new.send(:environment_lifecycle).move(original_path, moved_path) }
          recovered = state(root).fetch("worktrees").values.find { |item| item.fetch("path") == moved_path }
          assert_equal "running", recovered.fetch("environments").fetch("feature").fetch("status")
        ensure
          finish_child(child)
          record = state(root).fetch("worktrees").values.find { |item| item.fetch("path") == moved_path }
          entry = record&.dig("environments", "feature")
          Brunch::Managers::LocalProcess.new(entry.fetch("configuration")).stop(entry) if entry
        end
      end
    end
  end

  private

  def with_repo(manager: "command", command: nil, remove: "true")
    Dir.mktmpdir("brunch-concurrency") do |root|
      assert system("git", "-C", root, "init", "--quiet", "-b", "main")
      assert system("git", "-C", root, "config", "user.email", "test@example.com")
      assert system("git", "-C", root, "config", "user.name", "Test")
      config = if manager == "command"
                 { "manager" => manager, "commands" => { "start" => "true", "stop" => "true", "remove" => remove } }
               else
                 { "manager" => manager, "command" => command }
               end
      File.write(File.join(root, "brunch.yml"), YAML.dump(config))
      assert system("git", "-C", root, "add", ".")
      assert system("git", "-C", root, "commit", "--quiet", "-m", "initial")
      yield root
    end
  end

  def spawn_child(root, operation, stage = "none", *arguments)
    event_read, event_write = IO.pipe
    release_read, release_write = IO.pipe
    pid = Process.spawn(Gem.ruby, "-I", File.expand_path("../../lib", __dir__), "-e", CHILD,
                        root, operation, stage, *arguments, in: release_read, out: event_write, err: $stderr)
    event_write.close
    release_read.close
    { pid: pid, event: event_read, release: release_write }
  end

  def wait_for_barrier(child)
    assert child.fetch(:event).wait_readable(8), "child did not reach checkpoint"
    assert_equal "ready", child.fetch(:event).read(5)
  end

  def release(child) = child.fetch(:release).write("go")

  def assert_child_success(child)
    status = Timeout.timeout(8) { Process.waitpid2(child.fetch(:pid)).last }
    child[:reaped] = true
    assert status.success?, "child exited with #{status.inspect}"
  end

  def assert_child_killed(child)
    status = Timeout.timeout(8) { Process.waitpid2(child.fetch(:pid)).last }
    child[:reaped] = true
    assert status.signaled?
    assert_equal Signal.list.fetch("KILL"), status.termsig
  end

  def finish_child(child)
    Process.kill("KILL", child.fetch(:pid)) unless child[:reaped]
    Timeout.timeout(8) { Process.waitpid(child.fetch(:pid)) } unless child[:reaped]
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    child.fetch(:event).close
    child.fetch(:release).close
  end

  def run_brunch(root, action) = Dir.chdir(root) { Brunch::CLI.start([action]) }

  def state(root) = JSON.parse(File.read(File.join(root, ".git", "brunch", "state.json")))

  def current_entry(root)
    record = state(root).fetch("worktrees").values.first
    record.fetch("environments").fetch(record.fetch("current"))
  end
end
