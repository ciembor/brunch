# frozen_string_literal: true

require "set"
require_relative "configuration"
require_relative "compose_ports"

module Brunch
  # Assigns distinct available host ports and preserves Compose mapping identities.
  class PortAllocator
    def worktree_port_for(id, data, manager, base: Configuration::PORT_RANGE.begin, protocol: "tcp", host_ip: "", extra_reserved: [])
      reserved = (reserved_ports(data) + extra_reserved).to_set
      base = Configuration::PORT_RANGE.begin unless Configuration::PORT_RANGE.cover?(base)
      (base..Configuration::PORT_RANGE.end).chain(Configuration::PORT_RANGE.begin...base).find do |port|
        !reserved.include?(port) && manager.port_available?(port, protocol: protocol, host_ip: host_ip)
      end || abort("No free port for worktree #{id}.")
    end

    def reserved_ports(data)
      assigned_ports(data).uniq
    end

    def assigned_ports(data)
      data.fetch("worktrees", {}).values.flat_map do |record|
        [record["port"], *Array(record["ports"]).map { |mapping| mapping["host"] }]
      end.compact
    end

    def reserve_compose_ports(id, data, manager, mappings)
      record = data.fetch("worktrees").fetch(id)
      known = Array(record["ports"])
      others = data.fetch("worktrees").reject { |worktree_id, _record| worktree_id == id }
      reserved_elsewhere = reserved_ports("worktrees" => others).to_set
      used = Set.new
      assignments = mappings.map do |mapping|
        existing = known.find { |candidate| ComposePorts.key(candidate) == ComposePorts.key(mapping) }
        host = if existing && !used.include?(existing.fetch("host")) && !reserved_elsewhere.include?(existing.fetch("host"))
                 existing.fetch("host")
               else
                 preferred = mapping.fetch("published")
                 protocol = mapping.fetch("protocol")
                 host_ip = mapping.fetch("host_ip")
                 if !used.include?(preferred) && !reserved_elsewhere.include?(preferred) &&
                    manager.port_available?(preferred, protocol: protocol, host_ip: host_ip)
                   preferred
                 else
                   worktree_port_for(id, data, manager, base: preferred, protocol: protocol, host_ip: host_ip,
                                                        extra_reserved: used.to_a)
                 end
               end
        assignment = mapping.merge("host" => host)
        used << host
        assignment
      end
      record["ports"] = assignments
      record["port"] = assignments.first.fetch("host") unless assignments.empty?
      assignments
    end
  end
end
