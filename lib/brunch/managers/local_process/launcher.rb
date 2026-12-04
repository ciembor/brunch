# frozen_string_literal: true

module Brunch
  module Managers
    class LocalProcess
      # Starts a local process and records the identity needed for safe shutdown.
      class Launcher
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
          process = Brunch::Runtime::ProcessInspector.process_info(pid)
          return unless process

          group, state, started = process.values_at(:group, :state, :started)
          @entry["process_started"] = started if group == pid && !state.start_with?("Z")
        end
      end
    end
  end
end
