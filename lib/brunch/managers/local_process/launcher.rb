# frozen_string_literal: true

require "fcntl"

module Brunch
  module Managers
    class LocalProcess
      # Starts a local process and records the identity needed for safe shutdown.
      class Launcher
        START_GATE = 'IFS= read -r token <&3 || exit 0; exec 3<&-; exec sh -lc "$1"'

        def initialize(entry, configuration, environment)
          @entry = entry
          @configuration = configuration
          @environment = environment
          @gate_writer = nil
        end

        # :reek:TooManyStatements
        def start
          pid = launch
          Process.detach(pid)
          return false unless record_identity(pid)

          yield @entry if block_given?
          @gate_writer.write("go\n")
          true
        rescue Errno::EPIPE
          false
        ensure
          @gate_writer&.close
        end

        # :reek:TooManyStatements
        def launch
          log_path = log_path_for_entry
          reader, @gate_writer = IO.pipe
          reader.fcntl(Fcntl::F_SETFL, reader.fcntl(Fcntl::F_GETFL) & ~Fcntl::O_NONBLOCK)
          pid = Process.spawn(@environment, "sh", "-c", START_GATE, "brunch", @configuration.fetch("command"),
                              3 => reader, chdir: @entry.fetch("snapshot"), out: [log_path, "a"], err: [log_path, "a"], pgroup: true)
          @entry.update("pid" => pid, "log_path" => log_path)
          @entry.delete("process_started")
          pid
        ensure
          reader&.close unless reader&.closed?
        end

        def log_path_for_entry
          directory = @entry["source_type"] == "worktree" ? @entry.fetch("control") : @entry.fetch("snapshot")
          File.join(directory, ".brunch.log")
        end

        # :reek:TooManyStatements
        def record_identity(pid)
          process = Brunch::Runtime::ProcessInspector.process_info(pid)
          return false unless process

          group, state, started = process.values_at(:group, :state, :started)
          return false unless group == pid && !state.start_with?("Z")

          @entry["process_started"] = started
          true
        end
      end
    end
  end
end
