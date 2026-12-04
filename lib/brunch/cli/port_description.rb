# frozen_string_literal: true

module Brunch
  class CLI
    # Formats published Compose ports for terminal output.
    module PortDescription
      module_function

      def label(entry)
        mappings = Array(entry["ports"])
        return entry.fetch("port").to_s if mappings.empty?

        mappings.map { |mapping| compact(mapping) }.join(", ")
      end

      def compact(mapping)
        "#{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')}→#{mapping.fetch('host')}"
      end

      def detail(mapping)
        "#{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')} → 127.0.0.1:#{mapping.fetch('host')}"
      end
    end
  end
end
