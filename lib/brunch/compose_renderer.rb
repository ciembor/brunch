# frozen_string_literal: true

require "fileutils"
require "yaml"

module Brunch
  # Renders Compose and persists the host ports assigned to one worktree.
  class ComposeRenderer
    RenderRequest = Struct.new(:path, :entry, :manager)

    def initialize(state_repository, port_allocator, git_repository)
      @state_repository = state_repository
      @port_allocator = port_allocator
      @git_repository = git_repository
    end

    def render(path, entry, manager)
      perform_render(RenderRequest.new(path, entry, manager))
    rescue Psych::Exception => error
      raise Errors::ConfigurationError, "Could not parse rendered Compose configuration: #{error.message}"
    end

    def perform_render(request)
      request => { entry: }
      document = load_document(request)
      assignments = assign_ports(request, document)
      ComposePorts.rewrite(document, assignments)
      persist_render(entry, document, assignments)
    end

    def persist_render(entry, document, assignments)
      writer = self.class
      writer.update_entry(entry, writer.write_document(entry, document), assignments)
    end

    def load_document(request)
      request => { entry:, manager: }
      rendered, error = manager.render_compose(entry)
      raise Errors::OperationError, "Could not render #{entry.fetch('compose_file')}: #{error.strip}" unless rendered

      YAML.safe_load(rendered, permitted_classes: [], aliases: false)
    end

    def assign_ports(request, document)
      mappings = ComposePorts.extract(document)
      @state_repository.with_state_lock do |data|
        @port_allocator.reserve_compose_ports(reservation_for(request, data, mappings))
      end
    end

    def reservation_for(request, data, mappings)
      request => { path:, manager: }
      id = @git_repository.worktree_identity(path)
      PortAllocator::Reservation.new(id: id, data: data, manager: manager, mappings: mappings)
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
  end
end
