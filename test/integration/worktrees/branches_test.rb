# frozen_string_literal: true

require_relative "../../support/worktree_contract_support"

class WorktreeBranchesTest < WorktreeContractSupport
  def test_renamed_branch_keeps_its_environment_until_the_new_name_is_deleted
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "switch", "--quiet", "main")
        cli.send(:environment_lifecycle).activate(root)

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
        cli.send(:environment_lifecycle).activate(root)
        oid = cli.send(:git_output, "rev-parse", "main")
        cli.start(["branch-deleted", "main", oid])
        cli.start(["status"])
        assert cli.send(:state).fetch("worktrees").values.first.fetch("environments").key?("main")
        refute_includes manager.events, [:remove, "main"]

        cli.start(["branch-deleted", "main", oid])
        failed = Struct.new(:success?).new(false)
        Open3.stub(:capture2, ["", failed]) do
          assert_raises(Brunch::Errors::OperationError) { cli.send(:git_repository).local_branch_refs }
        end
      end
    end
  end

  def test_branch_settlement_ignores_stale_workers_and_waits_for_the_original_git
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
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
          cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
        oid = cli.send(:git_output, "rev-parse", "main")
        cli.send(:branch_environment_store).rename("main", "old")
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
        cli.send(:environment_lifecycle).activate(root)
        cli.send(:branch_environment_store).rename("main", "old")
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
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "switch", "--quiet", "main")
        cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "switch", "--quiet", "-c", "feature")
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "switch", "--quiet", "main")
        cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "-c", "source")
        cli.send(:environment_lifecycle).activate(root)
        assert system("git", "-C", root, "switch", "--quiet", "-c", "target")
        cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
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
        cli.send(:environment_lifecycle).activate(root)
        cli.send(:branch_environment_store).remove("other")
        manager.remove_result = false
        assert_raises(Brunch::Errors::OperationError) { cli.send(:branch_environment_store).remove("main") }
        assert cli.send(:state).fetch("worktrees").values.first.fetch("environments").key?("main")
        manager.remove_result = true
        cli.send(:branch_environment_store).remove("main")
        assert_empty cli.send(:state).fetch("worktrees")
      end
    end
  end

  def test_branch_reconciliation_ignores_worktree_removed_before_its_lock
    [[:rename_branch_environments, %w[main renamed]], [:remove_branch_environments, ["main"]]].each do |method, arguments|
      with_repo do |cli, root|
        Brunch::Managers.stub(:build, ManagerDouble.new) do
          cli.send(:environment_lifecycle).activate(root)
          repository = cli.send(:state_repository)
          cli.send(:branch_reconciler).send(:environment_store).define_singleton_method(:with_worktree_lock) do |_id, &operation|
            data = repository.read
            data.fetch("worktrees").clear
            repository.write(data)
            operation.call
          end
          cli.send(:branch_environment_store).send(method == :rename_branch_environments ? :rename : :remove, *arguments)
          assert_empty cli.send(:state).fetch("worktrees")
        end
      end
    end
  end

  def test_rename_does_not_replace_an_existing_environment
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        cli.send(:branch_environment_store).rename("main", "renamed")
        record = cli.send(:state).fetch("worktrees").values.first
        assert_equal "renamed", record.fetch("current")
        assert_equal "renamed", record.fetch("environments").fetch("renamed").fetch("ref")

        data = cli.send(:state)
        record = data.fetch("worktrees").values.first
        record.fetch("environments")["main"] = record.fetch("environments").fetch("renamed").dup
        cli.send(:state_repository).write(data)
        cli.send(:branch_environment_store).rename("renamed", "main")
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
        cli.send(:environment_lifecycle).activate(root)
        cli.send(:branch_environment_store).rename("missing", "main", replace_existing: true)
        assert cli.send(:state).fetch("worktrees").values.first.fetch("environments").key?("main")
        refute_includes manager.events, [:remove, "main"]
      end
    end
  end

  def test_forced_rename_replaces_destination_when_source_environment_exists
    with_repo do |cli, root|
      manager = ManagerDouble.new
      Brunch::Managers.stub(:build, manager) do
        cli.send(:environment_lifecycle).activate(root)
        cli.send(:branch_environment_store).rename("main", "source")
        data = cli.send(:state)
        record = data.fetch("worktrees").values.first
        record.fetch("environments")["target"] = record.fetch("environments").fetch("source").merge("ref" => "target")
        cli.send(:state_repository).write(data)

        cli.send(:branch_environment_store).rename("source", "target", replace_existing: true)

        environments = cli.send(:state).fetch("worktrees").values.first.fetch("environments")
        assert_equal "target", environments.fetch("target").fetch("ref")
        refute environments.key?("source")
        assert_includes manager.events, [:remove, "target"]
      end
    end
  end
end
