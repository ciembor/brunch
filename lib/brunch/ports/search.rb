# frozen_string_literal: true

module Brunch
  module Ports
    # Describes one search for a free host port.
    class Search < Struct.new(:id, :data, :manager, :base, :protocol, :host_ip, :extra_reserved, keyword_init: true)
      DEFAULTS = { base: Runtime::Configuration::PORT_RANGE.begin, protocol: "tcp", host_ip: "", extra_reserved: [] }.freeze

      def initialize(**attributes)
        super(**DEFAULTS.merge(attributes))
      end

      def candidates
        first, last = Runtime::Configuration::PORT_RANGE.minmax
        start = (first..last).cover?(base) ? base : first
        (start..last).chain(first...start)
      end
    end
  end
end
