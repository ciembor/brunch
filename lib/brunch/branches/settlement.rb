# frozen_string_literal: true

require "open3"
require "securerandom"

module Brunch
  module Branches
    module Settlement
      module_function

      def git_ancestor(pid = Process.ppid)
        find_git_ancestor(pid, 32)
      end

      def find_git_ancestor(pid, remaining)
        return if pid <= 1 || remaining.zero?

        process = process_info(pid)
        return unless process
        return git_identity(pid, process) if File.basename(process.fetch(:command)) == "git"

        find_git_ancestor(process.fetch(:parent), remaining - 1)
      end

      def git_identity(pid, process)
        { "pid" => pid, "started" => process.fetch(:started) }
      end

      def running?(identity)
        return false unless identity.is_a?(Hash) && identity["pid"].is_a?(Integer) && identity["started"].is_a?(String)

        pid = identity.fetch("pid")
        process = process_info(pid)
        return process_exists?(pid) unless process

        process.fetch(:started) == identity.fetch("started") && !process.fetch(:state).start_with?("Z")
      end

      def process_exists?(pid)
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      def token = SecureRandom.hex(16)

      def spawn_worker(root, ref, token)
        executable = File.expand_path("../../../exe/brunch", __dir__)
        pid = Process.spawn(Gem.ruby, executable, "branch-settled", ref, token,
                            chdir: root, in: File::NULL, out: File::NULL, err: File::NULL,
                            pgroup: true, close_others: true)
        Process.detach(pid)
      end

      def wait_for(identity)
        sleep 0.1 while running?(identity)
      end

      def process_info(pid)
        Brunch::Runtime::ProcessInspector.process_info(pid)
      end
    end
  end
end
