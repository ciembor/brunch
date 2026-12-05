# frozen_string_literal: true

require "digest"
require "json"

module Brunch
  module Worktrees
    # Creates and resumes one worktree environment.
    class Activator
      # Holds fixed activation inputs and the controlled results of each stage.
      # :reek:TooManyInstanceVariables
      class Activation
        attr_reader :id, :path, :ref, :head, :config, :manager, :existing, :current_ref, :previous, :port, :force, :entry

        # :reek:LongParameterList
        def initialize(id:, path:, ref:, head:, config:, manager:, force:)
          @id = id.dup.freeze
          @path = path.dup.freeze
          @ref = ref.dup.freeze
          @head = head.dup.freeze
          @config = JSON.parse(JSON.generate(config), freeze: true)
          @manager = manager
          @force = force
        end

        def observe!(existing, current_ref)
          @existing = existing && JSON.parse(JSON.generate(existing), freeze: true)
          @current_ref = current_ref&.dup&.freeze
        end

        def reserve!(previous, port)
          @previous = previous && JSON.parse(JSON.generate(previous), freeze: true)
          @port = port
        end

        def prepared!(entry) = (@entry = entry)

        def resumable? = existing && existing["snapshot"] == path && existing["status"] != "starting"

        def project = existing&.fetch("project") || "brunch-#{id[0, 12]}-#{Digest::SHA256.hexdigest(ref)[0, 12]}"
      end

      # Six explicit collaborators keep the activation dependency graph visible.
      # :reek:LongParameterList
      def initialize(configuration:, git_repository:, state_repository:, manager_factory:, activation_store:, activation_flow:)
        @configuration = configuration
        @git_repository = git_repository
        @state_repository = state_repository
        @manager_factory = manager_factory
        @activation_store = activation_store
        @activation_flow = activation_flow
      end

      def activate(path, force: false)
        path = File.realpath(path)
        id = @git_repository.worktree_identity(path)
        @state_repository.with_worktree_lock(id) { activate_locked(activation_for(id, path, force)) }
      end

      private

      def activation_for(id, path, force)
        ref, head = @git_repository.worktree_ref(path)
        config = @configuration.load(path)
        manager = @manager_factory.build(config)
        raise Brunch::Runtime::Errors::OperationError, "#{config.fetch('manager')} is unavailable." unless manager.available?

        Activation.new(id: id, path: path, ref: ref, head: head, config: config, manager: manager, force: force)
      end

      def activate_locked(activation)
        activation.observe!(*activation_store.state(activation))
        return if already_running?(activation)

        reserve_and_stop(activation)
        return if !activation.force && activation_flow.resume_existing(activation)

        activation_flow.replace(activation)
      end

      # :reek:FeatureEnvy
      def already_running?(activation)
        existing = activation.existing
        return false unless existing

        snapshot, status, config = existing.values_at("snapshot", "status", "configuration")
        return false if activation.force || snapshot != activation.path || status != "running" || activation.current_ref != activation.ref

        %w[running unknown].include?(@manager_factory.build(config).status(existing))
      end

      attr_reader :activation_store, :activation_flow

      # Reservation state belongs to Activation; persistence stays in the store.
      # :reek:FeatureEnvy
      def reserve_and_stop(activation)
        activation.reserve!(*activation_store.reserve(activation))
        previous = activation.previous
        stop_previous(activation) if previous
      end

      def stop_previous(activation)
        previous = activation.previous
        manager = @manager_factory.build(previous.fetch("configuration"))
        raise Brunch::Runtime::Errors::OperationError, "Could not stop previous environment for #{activation.path}." unless manager.stop(previous)

        activation_store.record_previous_stopped(activation)
      end
    end
  end
end
