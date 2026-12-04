# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tmpdir"
require_relative "../../lib/brunch"

class WorktreeContractSupport < Minitest::Test
  class ManagerDouble
    attr_accessor :available, :prepare_result, :create_result, :start_result, :stop_result, :resume_result, :reset_result, :remove_result,
                  :status_result
    attr_reader :events

    def initialize
      @events = []
      @available = true
      @prepare_result = true
      @create_result = true
      @start_result = true
      @stop_result = true
      @resume_result = true
      @reset_result = true
      @remove_result = true
      @status_result = "stopped"
    end

    def available? = available
    def prepare_environment(_entry, **_options) = prepare_result
    def status(_entry) = status_result
    def port_available?(_port, **_options) = true

    def create(entry)
      events << [:create, entry.fetch("ref")]
      create_result
    end

    def start(entry)
      events << [:start, entry.fetch("ref")]
      @status_result = "running" if start_result
      start_result
    end

    def stop(entry)
      events << [:stop, entry.fetch("ref")]
      @status_result = "stopped" if stop_result
      stop_result
    end

    def resume(entry)
      events << [:resume, entry.fetch("ref")]
      @status_result = "running" if resume_result
      resume_result
    end

    def reset(entry)
      events << [:reset, entry.fetch("ref")]
      reset_result
    end

    def remove(entry)
      events << [:remove, entry.fetch("ref")]
      remove_result
    end
  end

  def with_repo
    Dir.mktmpdir("brunch-worktree-test") do |directory|
      root = File.realpath(directory)
      assert system("git", "-C", root, "init", "--quiet", "-b", "main", out: File::NULL)
      assert system("git", "-C", root, "config", "maintenance.auto", "false")
      assert system("git", "-C", root, "config", "user.email", "test@example.com")
      assert system("git", "-C", root, "config", "user.name", "Test")
      File.write(File.join(root, "brunch.yml"), <<~YAML)
        manager: command
        commands:
          start: "true"
          stop: "true"
          remove: "true"
          logs: "echo logs:$1"
      YAML
      File.write(File.join(root, "app.txt"), "hello\n")
      assert system("git", "-C", root, "add", ".")
      assert system("git", "-C", root, "commit", "--quiet", "-m", "initial")
      Dir.chdir(root) { yield Brunch::CLI.new, root }
    end
  end

  def without_reflog(&)
    original_capture = Open3.method(:capture2)
    Open3.stub(:capture2, lambda { |*arguments|
      arguments[1] == "reflog" ? ["", Struct.new(:success?).new(false)] : original_capture.call(*arguments)
    }, &)
  end
end
