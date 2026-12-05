# frozen_string_literal: true

require "json"

module Brunch
  module Ports
    # Describes one search for a free host port.
    # :reek:TooManyInstanceVariables
    class Search
      attr_reader :id, :data, :manager, :base, :protocol, :host_ip, :extra_reserved

      DEFAULTS = { base: Runtime::Configuration::PORT_RANGE.begin, protocol: "tcp", host_ip: "", extra_reserved: [] }.freeze

      # :reek:LongParameterList
      def initialize(id:, data:, manager:, base: DEFAULTS[:base], protocol: DEFAULTS[:protocol], host_ip: DEFAULTS[:host_ip],
                     extra_reserved: DEFAULTS[:extra_reserved])
        @id = id.dup.freeze
        @data = JSON.parse(JSON.generate(data), freeze: true)
        @manager = manager
        @base = base
        @protocol = protocol.dup.freeze
        @host_ip = host_ip.dup.freeze
        @extra_reserved = extra_reserved.dup.freeze
        freeze
      end

      def ==(other)
        other.instance_of?(self.class) && [id, data, manager, base, protocol, host_ip, extra_reserved] ==
          [other.id, other.data, other.manager, other.base, other.protocol, other.host_ip, other.extra_reserved]
      end
      alias eql? ==

      def hash = [self.class, id, data, manager, base, protocol, host_ip, extra_reserved].hash

      def candidates
        first, last = Runtime::Configuration::PORT_RANGE.minmax
        start = (first..last).cover?(base) ? base : first
        (start..last).chain(first...start)
      end
    end
  end
end
