# frozen_string_literal: true

require "socket"

module Brunch
  module Ports
    # Checks whether a TCP or UDP address can be bound by the local host.
    class Probe
      def initialize(port, protocol, host_ip)
        @port = port
        @protocol = protocol
        @host_ip = host_ip
      end

      def available?
        socket = Socket.new(address_family, socket_type, 0)
        socket.bind(Socket.sockaddr_in(@port, address))
        socket.listen(1) if socket_type == Socket::SOCK_STREAM
        true
      rescue Errno::EADDRINUSE, Errno::EACCES, Errno::EADDRNOTAVAIL, Errno::EAFNOSUPPORT, SocketError
        false
      ensure
        socket&.close
      end

      def address = @host_ip.empty? ? "0.0.0.0" : @host_ip
      def address_family = address.include?(":") ? Socket::AF_INET6 : Socket::AF_INET
      def socket_type = @protocol == "udp" ? Socket::SOCK_DGRAM : Socket::SOCK_STREAM
    end
  end
end
