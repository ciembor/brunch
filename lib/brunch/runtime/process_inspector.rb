# frozen_string_literal: true

require "open3"

module Brunch
  module Runtime
    # Reads process identity independently of branch and environment lifecycles.
    module ProcessInspector
      module_function

      def process_info(pid)
        output, status = Open3.capture2("ps", "-p", pid.to_s, "-o", "ppid=,pgid=,lstart=,stat=,comm=", err: File::NULL)
        return unless status.success?

        parse_process_info(output)
      rescue Errno::ENOENT
        nil
      end

      def parse_process_info(output)
        fields = output.strip.split(/\s+/, 9)
        parent, group = fields
        return unless fields.length == 9 && parent.match?(/\A\d+\z/) && group.match?(/\A\d+\z/)

        { parent: parent.to_i, group: group.to_i, started: fields[2, 5].join(" "), state: fields[7], command: fields[8] }
      end

      # :reek:TooManyStatements
      def live_group?(group)
        output, status = Open3.capture2("ps", "-e", "-o", "pgid=,stat=", err: File::NULL)
        return false unless status.success?

        output.lines.any? do |line|
          recorded_group, state = line.strip.split(/\s+/, 2)
          recorded_group == group.to_s && state && !state.start_with?("Z")
        end
      rescue Errno::ENOENT
        false
      end
    end
  end
end
