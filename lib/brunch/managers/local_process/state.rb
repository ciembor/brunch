# frozen_string_literal: true

module Brunch
  module Managers
    class LocalProcess
      # Verifies a recorded process before signalling its process group.
      class State
        STOP_WAIT_ATTEMPTS = 100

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
          process = Brunch::Runtime::ProcessInspector.process_info(pid)
          return stop_orphaned_group(pid) unless process

          stop_verified(pid, process)
        end

        def stop_orphaned_group(pid)
          inspector = self.class
          return inspector.process_absent?(pid) unless inspector.live_group?(pid)
          return false unless @entry["process_started"].is_a?(String)

          Process.kill("TERM", -pid)
          wait_for_group(pid)
        end

        def stop_verified(pid, process)
          return false unless @entry["process_started"].is_a?(String)
          return !self.class.group_running?(pid) unless same_identity?(pid, process)

          Process.kill("TERM", -pid)
          wait_for_group(pid)
        end

        def same_identity?(pid, process)
          started, group = process.values_at(:started, :group)
          started == @entry.fetch("process_started") && group == pid
        end

        def wait_for_group(pid)
          STOP_WAIT_ATTEMPTS.times do
            return true unless self.class.live_group?(pid)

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
          inspector = self.class
          pid && !@entry["process_started"] && (inspector.live_group?(pid) || !inspector.process_absent?(pid))
        end

        def running?
          pid = @entry["pid"]
          return false unless pid && @entry["process_started"].is_a?(String)

          process = Brunch::Runtime::ProcessInspector.process_info(pid)
          return false if process && !same_identity?(pid, process)

          self.class.live_group?(pid)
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

        def self.live_group?(pid)
          group_running?(pid) && Brunch::Runtime::ProcessInspector.live_group?(pid)
        end
      end
    end
  end
end
