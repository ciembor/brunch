# frozen_string_literal: true

require "set"

module Brunch
  module Ports
    # Assigns distinct available host ports and preserves Compose mapping identities.
    class Allocator
      Reservation = Struct.new(:id, :data, :manager, :mappings, :active_environment, keyword_init: true) do
        def active?(record)
          observed = active_environment
          return observed unless observed.nil?

          record.fetch("environments", {}).values.any? { |entry| entry["status"] != "stopped" }
        end
      end
      ReservationState = Struct.new(:record, :known, :reserved, :used, keyword_init: true)

      def worktree_port_for(search)
        id, data, extra_reserved = search.to_h.fetch_values(:id, :data, :extra_reserved)
        reserved = (reserved_ports(data) + extra_reserved).to_set
        self.class.available_port(search, reserved) || raise(Brunch::Runtime::Errors::OperationError, "No free port for worktree #{id}.")
      end

      def self.available_port(search, reserved)
        manager, protocol, host_ip = search.to_h.fetch_values(:manager, :protocol, :host_ip)
        search.candidates.find do |port|
          !reserved.include?(port) && manager.port_available?(port, protocol: protocol, host_ip: host_ip)
        end
      end

      def reserved_ports(data) = assigned_ports(data).uniq

      def assigned_ports(data)
        data.fetch("worktrees", {}).values.flat_map { |record| record_ports(record) }.compact
      end

      def record_ports(record)
        port, mappings = record.values_at("port", "ports")
        [port, *Array(mappings).map { |mapping| mapping["host"] }]
      end

      def reserve_compose_ports(reservation)
        state = reservation_state(reservation)
        assignments = reservation.mappings.map { |mapping| assign_mapping(reservation, state, mapping) }
        self.class.save_assignments(state.record, assignments)
      end

      def reservation_state(reservation)
        id, data = reservation.to_h.fetch_values(:id, :data)
        worktrees = data.fetch("worktrees")
        record = worktrees.fetch(id)
        reserved = reserved_ports("worktrees" => worktrees.except(id)).to_set
        ReservationState.new(record: record, known: Array(record["ports"]), reserved: reserved, used: Set.new)
      end

      def assign_mapping(reservation, state, mapping)
        host = self.class.reusable_host(state, mapping, reservation) || select_host(reservation, state, mapping)
        state.used.add(host)
        mapping.merge("host" => host)
      end

      def self.reusable_host(state, mapping, reservation)
        known, reserved, used = state.to_h.fetch_values(:known, :reserved, :used)
        host = known_host(known, mapping)
        return if host.nil? || used.include?(host) || reserved.include?(host)

        host if reservation.active?(state.record) || reservation.manager.port_available?(host, protocol: mapping.fetch("protocol"),
                                                                                               host_ip: mapping.fetch("host_ip"))
      end

      def self.known_host(known, mapping)
        known.find { |item| Brunch::Ports::ComposeMappings.key(item) == Brunch::Ports::ComposeMappings.key(mapping) }&.fetch("host")
      end

      def select_host(reservation, state, mapping)
        allocator = self.class
        search = allocator.search_for(reservation, state, mapping)
        return search.base if allocator.preferred_available?(search, state)

        worktree_port_for(search)
      end

      def self.search_for(reservation, state, mapping)
        id, data, manager = reservation.to_h.fetch_values(:id, :data, :manager)
        base, protocol, host_ip = mapping.values_at("published", "protocol", "host_ip")
        Search.new(id: id, data: data, manager: manager, base: base, protocol: protocol, host_ip: host_ip,
                   extra_reserved: state.used.to_a)
      end

      def self.preferred_available?(search, state)
        used, reserved = state.to_h.fetch_values(:used, :reserved)
        base, protocol, host_ip, manager = search.to_h.fetch_values(:base, :protocol, :host_ip, :manager)
        !used.include?(base) && !reserved.include?(base) && manager.port_available?(base, protocol: protocol, host_ip: host_ip)
      end

      def self.save_assignments(record, assignments)
        updates = { "ports" => assignments }
        updates["port"] = assignments.first.fetch("host") unless assignments.empty?
        record.update(updates)
        assignments
      end
    end
  end
end
