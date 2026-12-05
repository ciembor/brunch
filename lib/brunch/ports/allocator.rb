# frozen_string_literal: true

require "set"
require "json"

module Brunch
  module Ports
    # Assigns distinct available host ports and preserves Compose mapping identities.
    class Allocator
      # Fixed parameters for a Compose port reservation attempt.
      class Reservation
        attr_reader :id, :data, :manager, :mappings, :active_environment

        def initialize(id:, manager:, mappings:, data: nil, active_environment: nil)
          @id = id.dup.freeze
          @data = data && JSON.parse(JSON.generate(data), freeze: true)
          @manager = manager
          @mappings = JSON.parse(JSON.generate(mappings), freeze: true)
          @active_environment = active_environment
          freeze
        end

        def ==(other)
          other.instance_of?(self.class) && [id, data, manager, mappings, active_environment] ==
            [other.id, other.data, other.manager, other.mappings, other.active_environment]
        end
        alias eql? ==

        def hash = [self.class, id, data, manager, mappings, active_environment].hash

        def active?(record)
          observed = active_environment
          return observed unless observed.nil?

          record.fetch("environments", {}).values.any? { |entry| entry["status"] != "stopped" }
        end

        def with_snapshot(snapshot)
          self.class.new(id: id, data: snapshot, manager: manager, mappings: mappings, active_environment: active_environment)
        end
      end

      # Tracks ports used within one reservation attempt.
      class ReservationState
        attr_reader :record

        def initialize(record:, known:, reserved:, blocked:)
          @record = record
          @known = known
          @reserved = reserved
          @blocked = blocked
          @used = Set.new
        end

        def used?(port) = @used.include?(port)
        def reserved?(port) = @reserved.include?(port)
        def include?(port) = @blocked.include?(port) || used?(port)
        def use!(port) = @used.add(port)
        def known_host(mapping) = Allocator.known_host(@known, mapping)
      end

      def worktree_port_for(search)
        reserved = (reserved_ports(search.data) + search.extra_reserved).to_set
        self.class.available_port(search, reserved) || raise(Brunch::Runtime::Errors::OperationError, "No free port for worktree #{search.id}.")
      end

      def self.available_port(search, reserved)
        search.candidates.find do |port|
          !reserved.include?(port) && search.manager.port_available?(port, protocol: search.protocol, host_ip: search.host_ip)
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
        reservation.mappings.map { |mapping| assign_mapping(reservation, state, mapping) }
      end

      # :reek:TooManyStatements
      def reservation_state(reservation)
        id = reservation.id
        data = reservation.data
        worktrees = data.fetch("worktrees")
        record = worktrees.fetch(id)
        reserved = reserved_ports("worktrees" => worktrees.except(id)).to_set
        blocked = reserved_ports(data).to_set
        ReservationState.new(record: record, known: Array(record["ports"]), reserved: reserved, blocked: blocked)
      end

      def assign_mapping(reservation, state, mapping)
        host = self.class.reusable_host(state, mapping, reservation) || select_host(reservation, state, mapping)
        state.use!(host)
        mapping.merge("host" => host)
      end

      def self.reusable_host(state, mapping, reservation)
        host = state.known_host(mapping)
        return if host.nil? || state.used?(host) || state.reserved?(host)

        host if reservation.active?(state.record) || reservation.manager.port_available?(host, protocol: mapping.fetch("protocol"),
                                                                                               host_ip: mapping.fetch("host_ip"))
      end

      def self.known_host(known, mapping)
        known.find { |item| Brunch::Ports::ComposeMappings.key(item) == Brunch::Ports::ComposeMappings.key(mapping) }&.fetch("host")
      end

      def select_host(reservation, state, mapping)
        allocator = self.class
        search = allocator.search_for(reservation, mapping)
        return search.base if allocator.preferred_available?(search, state)

        allocator.available_port(search, state) || raise(Brunch::Runtime::Errors::OperationError, "No free port for worktree #{search.id}.")
      end

      def self.search_for(reservation, mapping)
        base, protocol, host_ip = mapping.values_at("published", "protocol", "host_ip")
        Search.new(id: reservation.id, data: {}, manager: reservation.manager, base: base, protocol: protocol, host_ip: host_ip)
      end

      def self.preferred_available?(search, state)
        base = search.base
        !state.used?(base) && !state.reserved?(base) &&
          search.manager.port_available?(base, protocol: search.protocol, host_ip: search.host_ip)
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
