# frozen_string_literal: true

require "digest"
require "fileutils"
require "yaml"

module Brunch
  # Coordinates worktree environment creation, restart, stop, and removal.
  module EnvironmentLifecycle
    def worktree_manager(entry) = Managers.build(entry.fetch("configuration"))

    def current_worktree_entry(data, path = repo_root)
      id = worktree_identity(path)
      record = data.fetch("worktrees", {})[id]
      return [nil, nil] unless record

      [record, record.fetch("environments", {})[record["current"]]]
    end

    def render_compose_ports(path, entry, manager)
      rendered, error = manager.render_compose(entry)
      abort "Could not render #{entry.fetch('compose_file')}: #{error.strip}" unless rendered

      document = YAML.safe_load(rendered, permitted_classes: [], aliases: false)
      mappings = ComposePorts.extract(document)
      assignments = nil
      with_state_lock do |data|
        assignments = reserve_compose_ports(worktree_identity(path), data, manager, mappings)
      end
      ComposePorts.rewrite(document, assignments)
      target = File.join(entry.fetch("control"), "brunch-compose.yaml")
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, YAML.dump(document))
      entry["ports"] = assignments
      entry["port"] = assignments.first.fetch("host") unless assignments.empty?
      entry["rendered_compose"] = target
      entry
    rescue Psych::Exception => error
      raise Errors::ConfigurationError, "Could not parse rendered Compose configuration: #{error.message}"
    end

    def worktree_activate(path, force: false)
      path = File.realpath(path)
      id = worktree_identity(path)
      with_worktree_lock(id) do
        ref, head = worktree_ref(path)
        config = configuration(root: path)
        manager = Managers.build(config)
        abort "#{config.fetch('manager')} is unavailable." unless manager.available?

        existing = nil
        current_ref = nil
        with_state_lock do |data|
          record = data.fetch("worktrees", {})[id]
          existing = record&.fetch("environments", {})&.[](ref)
          current_ref = record&.[]("current")
        end
        if existing && !force && existing["snapshot"] == path && existing["status"] == "running" &&
           current_ref == ref && worktree_manager(existing).status(existing) != "stopped"
          return
        end

        previous = nil
        port = nil
        with_state_lock do |data|
          record = (data["worktrees"] ||= {})[id] ||= { "path" => path, "environments" => {} }
          previous = record.fetch("environments")[record["current"]] if record["current"] && record["current"] != ref
          port = record["port"] ||= worktree_port_for(id, data, manager, base: config.fetch("preferred_port"))
          record["path"] = path
        end
        if previous
          abort "Could not stop previous environment for #{path}." unless worktree_manager(previous).stop(previous)
          with_state_lock do |data|
            data.fetch("worktrees").fetch(id).fetch("environments").fetch(previous.fetch("ref"))["status"] = "stopped"
          end
        end
        if existing && !force && existing["snapshot"] == path && existing["status"] != "starting"
          with_state_lock { |data| data.fetch("worktrees").fetch(id)["current"] = ref }
          if worktree_manager(existing).resume(existing) { |started| checkpoint_worktree_process(id, ref, started) }
            with_state_lock do |data|
              data.fetch("worktrees").fetch(id).fetch("environments")[ref] = existing.merge("status" => "running")
            end
            puts "Resumed #{ref} in #{path} at http://127.0.0.1:#{existing.fetch('port')}"
            return
          end

          warn "Could not resume #{ref}; recreating its environment."
          force = true
        end
        abort "Could not reset environment for #{path}." if existing && !worktree_manager(existing).reset(existing)

        project = existing ? existing.fetch("project") : "brunch-#{id[0, 12]}-#{Digest::SHA256.hexdigest(ref)[0, 12]}"
        control = existing ? existing.fetch("control") : File.join(state_root, "controls", project)
        archive_ref(head, control)
        compose_file = config.fetch("compose_file")
        if %w[docker_compose podman_compose].include?(config.fetch("manager"))
          source_file = File.join(path, compose_file)
          abort "Missing #{compose_file} in #{path}." unless File.file?(source_file)
          unless auto_ports?(config)
            destination = File.join(control, compose_file)
            FileUtils.mkdir_p(File.dirname(destination))
            FileUtils.cp(source_file, destination)
          end
        end
        entry = { "source_type" => "worktree", "snapshot" => path, "control" => control,
                  "ref" => ref, "head" => head, "port" => port, "project" => project,
                  "compose_file" => compose_file, "configuration" => config, "status" => "starting" }
        entry = render_compose_ports(path, entry, manager) if auto_ports?(config)
        with_state_lock do |data|
          record = data.fetch("worktrees").fetch(id)
          record.fetch("environments")[ref] = entry
          record["current"] = ref
        end
        abort "Could not create environment for #{path}." unless manager.create(entry)
        abort "Could not start environment for #{path}." unless manager.start(entry) { |started| checkpoint_worktree_process(id, ref, started) }
        with_state_lock do |data|
          data.fetch("worktrees").fetch(id).fetch("environments")[ref] = entry.merge("status" => "running")
        end
        puts "Started #{ref} in #{path} at http://127.0.0.1:#{entry.fetch('port')}"
      end
    end

    def checkpoint_worktree_process(id, ref, entry)
      with_state_lock do |data|
        data.fetch("worktrees").fetch(id).fetch("environments")[ref] = entry
      end
    end

    def worktree_stop(path)
      id = worktree_identity(path)
      with_worktree_lock(id) do
        with_state_lock do |data|
          _record, entry = current_worktree_entry(data, path)
          raise Errors::OperationError, "No Brunch environment in this worktree." unless entry

          abort "Could not stop #{entry.fetch('project')}." unless worktree_manager(entry).stop(entry)
          entry["status"] = "stopped"
          puts "Stopped #{entry.fetch('project')}."
        end
      end
    end

    def worktree_remove(path)
      path = canonical_worktree_path(path)
      data = state
      id, = data.fetch("worktrees", {}).find { |_key, record| record["path"] == path }
      return unless id

      with_worktree_lock(id) do
        record = state.fetch("worktrees", {})[id]
        return unless record

        record.fetch("environments").each do |ref, entry|
          abort "Could not remove environment #{ref}." unless worktree_manager(entry).remove(entry)

          with_state_lock do |locked|
            locked.fetch("worktrees").fetch(id).fetch("environments").delete(ref)
          end
        end
        with_state_lock { |locked| locked.fetch("worktrees").delete(id) }
        puts "Removed Brunch environments for #{path}."
      end
    end

    def worktree_move(old_path, new_path)
      old_path = canonical_worktree_path(old_path)
      new_path = File.realpath(new_path)
      data = state
      id, = data.fetch("worktrees", {}).find { |_key, record| record["path"] == old_path }
      return worktree_activate(new_path) unless id

      with_worktree_lock(id) do
        record = state.fetch("worktrees").fetch(id)
        record.fetch("environments").each_value do |entry|
          next unless entry["status"] == "running"

          abort "Could not stop environment during worktree move." unless worktree_manager(entry).stop(entry)
        end
        with_state_lock do |locked|
          updated = locked.fetch("worktrees").fetch(id)
          updated["path"] = new_path
          updated.fetch("environments").each_value do |entry|
            entry["snapshot"] = new_path
            entry["status"] = "stopped"
          end
        end
      end
      worktree_activate(new_path, force: true)
    end

    def worktree_repair(path)
      path = File.realpath(path)
      record = state.fetch("worktrees", {})[worktree_identity(path)]
      if record && record.fetch("path") != path
        worktree_move(record.fetch("path"), path)
      else
        worktree_activate(path)
      end
    end

    def worktree_cleanup
      paths = worktree_paths
      identities = paths.each_with_object({}) do |path, result|
        result[worktree_identity(path)] = path if File.directory?(path)
      end
      data = state
      data.fetch("worktrees", {}).each do |id, record|
        path = record.fetch("path")
        if identities[id] && identities[id] != path
          worktree_move(path, identities[id])
        elsif !paths.include?(path)
          worktree_remove(path)
        end
      end
    end
  end
end
