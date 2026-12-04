# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tmpdir"
require_relative "../../lib/brunch"

class CliContractTest < Minitest::Test
  def with_cli
    Dir.mktmpdir("brunch-cli-test") do |directory|
      root = File.realpath(directory)
      state_root = File.join(root, ".git", "brunch")
      FileUtils.mkdir_p(state_root)
      cli = Brunch::CLI.new
      cli.define_singleton_method(:repo_root) { root }
      cli.define_singleton_method(:state_root) { state_root }
      previous = Dir.pwd
      Dir.chdir(root)
      yield cli, root
    ensure
      Dir.chdir(previous) if previous
    end
  end

  def test_dispatch_install_version_and_operational_errors
    with_cli do |cli, root|
      calls = []
      result = 7
      cli.define_singleton_method(:worktree_command) do |arguments|
        calls << arguments
        raise result if result.is_a?(Exception)

        result
      end
      assert_equal 7, cli.start(["status"])
      assert_equal [["status"]], calls
      %w[version --version -v].each do |option|
        output, = capture_io { assert_equal 0, cli.start([option]) }
        assert_equal "#{Brunch::VERSION}\n", output
      end
      Brunch::Hooks.stub(:install, -> { calls << ["install"] }) { assert_equal 0, cli.start(["install"]) }
      assert_includes calls, ["install"]

      result = Brunch::CLI::OperationError.new("failed")
      _output, error = capture_io { assert_equal 1, cli.start(["status"]) }
      assert_includes error, "failed"
      result = Brunch::CLI::ConfigurationError.new("invalid")
      _output, error = capture_io { assert_equal 64, cli.start(["status"]) }
      assert_includes error, "invalid"

      result = Errno::EACCES.new("state.json")
      _output, error = capture_io { assert_equal 1, cli.start(["status"]) }
      assert_includes error, "System operation failed"
      assert_includes error, "state.json"

      result = IOError.new("cannot read state")
      _output, error = capture_io { assert_equal 1, cli.start(["status"]) }
      assert_includes error, "cannot read state"

      subdirectory = File.join(root, "nested")
      Dir.mkdir(subdirectory)
      Dir.chdir(subdirectory)
      assert_equal 0, cli.start(["version"])
      assert_equal subdirectory, Dir.pwd
      result = 7
      assert_equal 7, cli.start(["status"])
      assert_equal root, Dir.pwd
    end
  end

  def test_version_works_outside_a_git_repository
    Dir.mktmpdir("brunch-version-test") do |directory|
      root = File.realpath(directory)
      Dir.chdir(root) do
        %w[version --version -v].each do |option|
          output, error = capture_io { assert_equal 0, Brunch::CLI.start([option]) }
          assert_equal "#{Brunch::VERSION}\n", output
          assert_empty error
          assert_equal root, Dir.pwd
        end
      end
    end
  end

  def test_components_can_be_injected_into_cli
    configuration = Object.new
    configuration.define_singleton_method(:load) { |_root| { "preferred_port" => 4000 } }
    git_repository = Object.new
    git_repository.define_singleton_method(:root) { "/injected/repo" }
    state_repository = Object.new
    state_repository.define_singleton_method(:read) { { "worktrees" => { "injected" => {} } } }
    port_allocator = Object.new
    port_allocator.define_singleton_method(:worktree_port_for) do |search|
      search.base + 1
    end

    cli = Brunch::CLI.new(configuration: configuration, git_repository: git_repository,
                          state_repository: state_repository, port_allocator: port_allocator)
    assert_equal "/injected/repo", cli.send(:repo_root)
    assert_equal({ "worktrees" => { "injected" => {} } }, cli.send(:state))
    assert_equal 4000, cli.send(:configuration).fetch("preferred_port")
    search = Brunch::PortAllocator::Search.new(id: "injected", data: {}, manager: Object.new, base: 4000)
    assert_equal 4001, cli.send(:port_allocator).worktree_port_for(search)
  end

  def test_version_file_is_executed_under_coverage
    path = File.expand_path("../../lib/brunch/version.rb", __dir__)
    current = Brunch::VERSION
    Brunch.send(:remove_const, :VERSION)
    load path
    assert_equal current, Brunch::VERSION
  end
end
