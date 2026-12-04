# frozen_string_literal: true

require "fileutils"
require "yaml"

module Brunch
  module Managers
    module Compose
      # Renders Compose and persists the host ports assigned to one worktree.
      # Rendering passes three ordinary arguments; a wrapper would carry no behavior.
      # :reek:DataClump
      class Renderer
        def initialize(state_repository, port_allocator, git_repository, manager_factory = Brunch::Managers)
          @state_repository = state_repository
          @port_allocator = port_allocator
          @git_repository = git_repository
          @manager_factory = manager_factory
        end

        def render(path, entry, manager)
          perform_render(path, entry, manager)
        rescue Psych::Exception => error
          raise Brunch::Runtime::Errors::ConfigurationError, "Could not parse rendered Compose configuration: #{error.message}"
        end

        def perform_render(path, entry, manager)
          document = load_document(entry, manager)
          assignments = assign_ports(path, manager, document)
          Brunch::Ports::ComposeMappings.rewrite(document, assignments)
          persist_render(entry, document, assignments)
        end

        def persist_render(entry, document, assignments)
          writer = self.class
          writer.update_entry(entry, writer.write_document(entry, document), assignments)
        end

        def load_document(entry, manager)
          rendered, error = manager.render_compose(entry)
          raise Brunch::Runtime::Errors::OperationError, "Could not render #{entry.fetch('compose_file')}: #{error.strip}" unless rendered

          YAML.safe_load(rendered, permitted_classes: [], aliases: false)
        end

        def assign_ports(path, manager, document)
          reservation = reservation_for(path, manager, document)
          loop do
            result = reserve_snapshot(reservation)
            return result unless result.equal?(Brunch::State::Repository::NO_WRITE)
          end
        end

        def reserve_snapshot(reservation)
          reservation.data = @state_repository.read
          assignments = @port_allocator.reserve_compose_ports(reservation)
          @state_repository.with_state_lock { |data| commit_assignments(data, reservation.id, assignments) }
        end

        # Compare against the latest state under the lock before committing.
        # :reek:FeatureEnvy
        def commit_assignments(data, id, assignments)
          worktrees = data.fetch("worktrees")
          reserved = @port_allocator.reserved_ports("worktrees" => worktrees.except(id))
          return Brunch::State::Repository::NO_WRITE if assignments.any? { |mapping| reserved.include?(mapping.fetch("host")) }

          Brunch::Ports::Allocator.save_assignments(worktrees.fetch(id), assignments)
        end

        def reservation_for(path, manager, document)
          id = @git_repository.worktree_identity(path)
          Brunch::Ports::Allocator::Reservation.new(id: id, manager: manager,
                                                    mappings: Brunch::Ports::ComposeMappings.extract(document),
                                                    active_environment: active_environment?(id))
        end

        def active_environment?(id)
          record = @state_repository.read.fetch("worktrees", {})[id]
          return false unless record

          record.fetch("environments", {}).values.any? do |entry|
            @manager_factory.build(entry.fetch("configuration")).status(entry) != "stopped"
          end
        end

        def self.write_document(entry, document)
          target = File.join(entry.fetch("control"), "brunch-compose.yaml")
          FileUtils.mkdir_p(File.dirname(target))
          File.write(target, YAML.dump(document))
          target
        end

        def self.update_entry(entry, target, assignments)
          entry["ports"] = assignments
          entry["port"] = assignments.first.fetch("host") unless assignments.empty?
          entry["rendered_compose"] = target
          entry
        end

        private :perform_render, :persist_render, :load_document, :assign_ports, :reservation_for, :active_environment?,
                :reserve_snapshot, :commit_assignments
      end
    end
  end
end
