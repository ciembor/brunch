# frozen_string_literal: true

require_relative "../../test_helper"
require_relative "../../../lib/brunch"

class WorktreeActivationRecordTest < Minitest::Test
  def test_reserve_keeps_the_existing_record_api
    manager = Object.new
    manager.define_singleton_method(:port_available?) { |_port, **_options| true }
    activation = Struct.new(:id, :path, :ref, :manager, :config)
                       .new("id", "/worktree", "main", manager, "preferred_port" => 3000)
    data = { "worktrees" => {} }
    record = Brunch::Worktrees::Activation::Record.reserve_from(data, activation)

    assert_equal [nil, 3000], record.reserve(Brunch::Ports::Allocator.new)
    assert_equal 3000, data.fetch("worktrees").fetch("id").fetch("port")
  end

  def test_reserve_reuses_saved_port
    manager = Object.new
    manager.define_singleton_method(:port_available?) { |_port, **_options| raise "port probe was unnecessary" }
    activation = Struct.new(:id, :path, :ref, :manager, :config)
                       .new("id", "/worktree", "main", manager, "preferred_port" => 3000)
    data = { "worktrees" => { "id" => { "path" => "/worktree", "port" => 3001, "environments" => {} } } }
    record = Brunch::Worktrees::Activation::Record.reserve_from(data, activation)

    assert_equal [nil, 3001], record.reserve(Brunch::Ports::Allocator.new)
  end
end
