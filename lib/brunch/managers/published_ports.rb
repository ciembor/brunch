# frozen_string_literal: true

module Brunch
  module Managers
    # Checks ports already published by a Compose engine.
    class PublishedPorts
      def initialize(port, protocol, host_ip)
        @port = port
        @protocol = protocol
        @host_ip = host_ip
      end

      def conflict?(output)
        output.scan(%r{([^,\s]+?):(\d+)->\d+/(tcp|udp)}).any? do |address, mapped_port, mapped_protocol|
          mapped_port.to_i == @port && mapped_protocol == @protocol && host_ip_conflict?(address)
        end
      end

      def host_ip_conflict?(bound)
        return true if @host_ip.empty? || %w[0.0.0.0 ::].include?(bound)

        ipv6_address = bound.include?(":")
        bound == @host_ip || (@host_ip == "0.0.0.0" && !ipv6_address) || (@host_ip == "::" && ipv6_address)
      end
    end
  end
end
