# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"
require_relative "../../../lib/brunch"

class BranchEnvironmentStoreTest < Minitest::Test
  def test_rename_writes_only_worktrees_that_contain_the_branch
    Dir.mktmpdir("brunch-rename-state") do |root|
      repository = Brunch::State::Repository.new(root)
      main = { "ref" => "main", "configuration" => {}, "snapshot" => "/first",
               "project" => "main", "port" => 3000, "status" => "stopped" }
      feature = main.merge("ref" => "feature", "snapshot" => "/second", "project" => "feature", "port" => 3001)
      repository.write("worktrees" => {
                         "first" => { "path" => "/first", "current" => "main",
                                      "environments" => { "main" => main } },
                         "second" => { "path" => "/second", "current" => "feature",
                                       "environments" => { "feature" => feature } }
                       })
      writes = 0
      original_write = repository.method(:write)
      repository.define_singleton_method(:write) do |value|
        writes += 1
        original_write.call(value)
      end

      Brunch::Branches::EnvironmentStore.new(repository, nil, nil).rename("main", "renamed")

      assert_equal 1, writes
      records = repository.read.fetch("worktrees")
      assert_equal "renamed", records.fetch("first").fetch("current")
      assert_equal ["renamed"], records.fetch("first").fetch("environments").keys
      assert_equal "feature", records.fetch("second").fetch("current")
      request = Brunch::Branches::EnvironmentStore::Rename.new(old_ref: "absent", new_ref: "renamed", replace_existing: false)
      assert_nil request.update(records.fetch("second"))
    end
  end
end
