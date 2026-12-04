# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"
require_relative "../../../lib/brunch"

class StateModelsTest < Minitest::Test
  def test_environment_transitions_preserve_the_json_shape
    entry = { "ref" => "main", "status" => "starting", "pid" => 12 }
    environment = Brunch::State::Environment.new(entry)
    assert_same entry, environment.mark_running!("pid" => 34, "status" => "starting")
    assert_equal({ "ref" => "main", "status" => "running", "pid" => 34 }, entry)
    assert_same entry, environment.mark_running!
    assert_same entry, environment.mark_stopped!
    assert_equal "stopped", entry.fetch("status")
    assert_same entry, environment.relocate!("/new/worktree")
    assert_equal "/new/worktree", entry.fetch("snapshot")
    assert_equal "stopped", entry.fetch("status")

    entry.delete("status")
    environment.mark_stopped!
    assert_equal "stopped", entry.fetch("status")
    entry["status"] = "starting"
    environment.mark_stopped!
    assert_equal "stopped", entry.fetch("status")
    entry["status"] = "unknown"
    error = assert_raises(Brunch::Errors::ConfigurationError) { environment.mark_stopped! }
    assert_includes error.message, "unknown"
  end

  def test_worktree_record_tracks_current_ref_and_serializes_unchanged
    Dir.mktmpdir("brunch-state-model") do |root|
      entries = { "main" => { "status" => "running" }, "feature" => { "status" => "stopped" } }
      record = { "path" => root, "current" => "main", "environments" => entries }
      worktree = Brunch::State::WorktreeRecord.new(record)
      assert_instance_of Brunch::State::Environment, worktree.environment("main")
      assert_equal "feature", worktree.mark_current!("feature")
      assert_equal "feature", record.fetch("current")
      refute worktree.remove_environment!("main")
      assert_equal "feature", record.fetch("current")
      assert worktree.remove_environment!("feature")
      assert_nil record.fetch("current")

      repository = Brunch::State::Repository.new(root)
      repository.write("worktrees" => { "id" => record })
      assert_equal({ "worktrees" => { "id" => record } }, repository.read)
    end
  end
end
