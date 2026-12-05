# frozen_string_literal: true

require_relative "../test_helper"
require "tmpdir"
require_relative "../../lib/brunch"

class ImmutabilityTest < Minitest::Test
  def test_configuration_is_deeply_immutable
    Dir.mktmpdir do |root|
      File.write(File.join(root, "brunch.yml"), "manager: command\ncommands:\n  start: echo ready\n  stop: 'true'\n  remove: 'true'\n")
      config = Brunch::Configuration.new.load(root)
      assert config.frozen?
      assert config.fetch("commands").frozen?
      assert_raises(FrozenError) { config.fetch("commands").fetch("start").replace("broken") }
      manager = Brunch::Managers.build(config)
      assert_raises(FrozenError) { manager.configuration.fetch("commands")["start"] = "broken" }
    end
  end

  def test_state_read_is_deeply_immutable_and_transaction_is_writable
    Dir.mktmpdir do |root|
      repository = Brunch::StateRepository.new(root)
      assert_raises(FrozenError) { repository.read.fetch("worktrees")["id"] = {} }
      repository.with_state_lock { |data| data.fetch("worktrees")["id"] = { "path" => "one", "port" => 3000 } }
      snapshot = repository.read
      assert_raises(FrozenError) { snapshot.fetch("worktrees").fetch("id").fetch("path").replace("two") }
      assert_raises(FrozenError) { snapshot.fetch("worktrees").fetch("id")["port"] = 3001 }
      assert_equal "one", repository.read.fetch("worktrees").fetch("id").fetch("path")
    end
  end

  def test_search_and_reservation_copy_nested_input
    manager = Object.new
    data = { "worktrees" => { "id" => { "ports" => [{ "host" => 3000 }] } } }
    mappings = [{ "service" => "web".dup, "published" => 3000 }]
    search = Brunch::Ports::Search.new(id: "id", data: data, manager: manager, extra_reserved: [3001])
    reservation = Brunch::Ports::Allocator::Reservation.new(id: "id", data: data, manager: manager, mappings: mappings)
    data.fetch("worktrees").fetch("id").fetch("ports").first["host"] = 3002
    mappings.first["service"].replace("api")
    assert_equal 3000, search.data.fetch("worktrees").fetch("id").fetch("ports").first.fetch("host")
    assert_equal "web", reservation.mappings.first.fetch("service")
    assert_raises(FrozenError) { search.data.fetch("worktrees").fetch("id").fetch("ports") << {} }
    assert_raises(FrozenError) { reservation.mappings.first["service"] = "api" }
    assert_raises(FrozenError) { search.extra_reserved << 3003 }
    assert_same manager, reservation.manager
  end

  def test_value_objects_keep_struct_value_equality
    manager = Object.new
    deletion = Brunch::Branches::Deletion::Record.new(ref: "main", value: "oid")
    constructors = [
      -> { Brunch::Git::Repository::BranchRename.new(old_ref: "old", old_oid: nil, new_ref: "new") },
      -> { Brunch::Worktrees::Move.new(id: "id", path: "/path") },
      -> { Brunch::Worktrees::Maintenance::CleanupSnapshot.new(identities: { "id" => "/path" }, paths: ["/path"]) },
      -> { Brunch::Branches::Deletion::Event.new(ref: "main", oid: "oid", git: nil, token: nil) },
      -> { Brunch::Branches::Deletion::Record.new(ref: "main", value: { "oid" => "oid" }) },
      -> { Brunch::Branches::Deletion::SettlementRequest.new(ref: "main", token: nil, deletion: deletion) },
      -> { Brunch::Branches::EnvironmentStore::Rename.new(old_ref: "old", new_ref: "new", replace_existing: false) },
      -> { Brunch::Branches::EnvironmentStore::Branch.new(id: "id", ref: "main") },
      -> { Brunch::Ports::Search.new(id: "id", data: {}, manager: manager) },
      -> { Brunch::Ports::Allocator::Reservation.new(id: "id", data: {}, manager: manager, mappings: []) }
    ]
    constructors.each do |build|
      first = build.call
      second = build.call
      assert_equal first, second
      assert first.eql?(second)
      assert_equal first.hash, second.hash
      refute_equal first, Object.new
      assert first.frozen?
    end
  end

  def test_deletion_value_objects_copy_nested_collections
    original = { "git" => { "tags" => ["first".dup] } }
    event = Brunch::Branches::Deletion::Event.new(ref: "main", oid: "oid", git: original, token: "token")
    record = Brunch::Branches::Deletion::Record.new(ref: "main", value: original)
    original.fetch("git").fetch("tags").first.replace("changed")

    assert_equal "first", event.git.fetch("git").fetch("tags").first
    assert_equal "first", record.value.fetch("git").fetch("tags").first
    assert_raises(FrozenError) { event.git.fetch("git").fetch("tags") << "second" }
    assert_raises(FrozenError) { record.value.fetch("git").fetch("tags").first.replace("second") }
  end

  def test_activation_keeps_fixed_inputs_immutable_and_has_no_public_setters
    config = { "preferred_port" => 3000, "commands" => { "start" => "true" } }
    path = "/worktree".dup
    activation = Brunch::Worktrees::Activator::Activation.new(id: "id", path: path, ref: "main", head: "oid",
                                                              config: config, manager: Object.new, force: false)
    path.replace("/changed")
    config.fetch("commands")["start"] = "false"
    assert_equal "/worktree", activation.path
    assert_equal "true", activation.config.fetch("commands").fetch("start")
    assert_raises(FrozenError) { activation.config.fetch("commands")["start"] = "changed" }
    refute_respond_to activation, :entry=
    refute_respond_to activation, :port=
  end
end
