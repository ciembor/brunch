# frozen_string_literal: true

module Brunch
  # Starts a local process and records the identity needed for safe shutdown.
  class LocalProcessLauncher
    def initialize(entry, configuration, environment)
      @entry = entry
      @configuration = configuration
      @environment = environment
    end

    def start
      pid = launch
      record_identity(pid)
      Process.detach(pid)
      true
    end

    def launch
      log_path = log_path_for_entry
      pid = Process.spawn(@environment, "sh", "-lc", @configuration.fetch("command"), chdir: @entry.fetch("snapshot"),
                                                                                      out: [log_path, "a"], err: [log_path, "a"], pgroup: true)
      @entry.update("pid" => pid, "log_path" => log_path)
      @entry.delete("process_started")
      pid
    end

    def log_path_for_entry
      directory = @entry["source_type"] == "worktree" ? @entry.fetch("control") : @entry.fetch("snapshot")
      File.join(directory, ".brunch.log")
    end

    def record_identity(pid)
      process = ProcessInspector.process_info(pid)
      return unless process

      group, state, started = process.values_at(:group, :state, :started)
      @entry["process_started"] = started if group == pid && !state.start_with?("Z")
    end
  end

  # Verifies a recorded process before signalling its process group.
  class LocalProcessState
    STOP_WAIT_ATTEMPTS = 100
    Identity = Struct.new(:pid, :process)

    def initialize(entry, sleeper)
      @entry = entry
      @sleeper = sleeper
    end

    def stop
      pid = @entry["pid"]
      return true unless pid

      stop_inspected(pid)
    rescue Errno::ESRCH
      true
    rescue Errno::EPERM
      false
    end

    def stop_inspected(pid)
      process = ProcessInspector.process_info(pid)
      return self.class.process_absent?(pid) unless process

      stop_present_process(Identity.new(pid, process))
    end

    def stop_present_process(identity)
      process = identity.to_h.fetch(:process)
      return true if process.fetch(:state).start_with?("Z")

      stop_verified(identity)
    end

    def stop_verified(identity)
      pid = identity.to_h.fetch(:pid)
      return false unless @entry["process_started"].is_a?(String)
      return !self.class.group_running?(pid) unless same_identity?(identity)

      Process.kill("TERM", -pid)
      wait_for_group(pid)
    end

    def same_identity?(identity)
      pid, process = identity.to_h.fetch_values(:pid, :process)
      started, group = process.values_at(:started, :group)
      started == @entry.fetch("process_started") && group == pid
    end

    def wait_for_group(pid)
      STOP_WAIT_ATTEMPTS.times do
        return true unless self.class.group_running?(pid)

        @sleeper.call(0.02)
      end
      false
    end

    def status
      return "running" if running?
      return "unknown" if unknown?

      "stopped"
    end

    def unknown?
      pid = @entry["pid"]
      pid && !@entry["process_started"] && !self.class.process_absent?(pid)
    end

    def running?
      pid = @entry["pid"]
      return false unless pid && @entry["process_started"].is_a?(String)

      process = ProcessInspector.process_info(pid)
      process && same_identity?(Identity.new(pid, process)) && !process.fetch(:state).start_with?("Z")
    end

    def self.process_absent?(pid)
      Process.kill(0, pid)
      false
    rescue Errno::ESRCH
      true
    rescue Errno::EPERM
      false
    end

    def self.group_running?(pid)
      Process.kill(0, -pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end
  end
end
