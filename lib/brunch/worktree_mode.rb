# frozen_string_literal: true

require "digest"
require "set"

module Brunch
  module WorktreeMode
    def worktree_command(arguments)
      case arguments
      in ["worktree-event", "worktree-created", path, *_]
        worktree_activate(path) if File.directory?(path)
      in ["worktree-event", "worktree-removed" | "worktree-pruned", path, *_]
        worktree_remove(path)
      in ["worktree-event", "worktree-moved", old_path, new_path, *_]
        worktree_move(old_path, new_path)
      in ["worktree-event", "worktree-repaired", path, *_]
        worktree_repair(path) if File.directory?(path)
      in ["activate"] then worktree_activate(repo_root)
      in ["restart"] then worktree_activate(repo_root, force: true)
      in ["start", ref]
        abort "Start the checked-out branch from its worktree." unless ref == worktree_ref(repo_root).first
        worktree_activate(repo_root)
      in ["stop"] then worktree_stop(repo_root)
      in ["branch-deleted", ref, oid] then record_deleted_branch(ref, oid)
      in ["branch-settled", ref, token] then settle_deleted_branch(ref, token)
      in ["cleanup"] | ["register", _] then worktree_cleanup
      in ["status"] then worktree_status
      in ["list"] | ["ports"] then worktree_ports
      in ["watch"] then worktree_watch
      in ["port"] then worktree_port
      in ["port", service, target] then worktree_port(service, target)
      in ["logs", *arguments] then worktree_logs(arguments)
      in ["run", "--", *command] if !command.empty? then worktree_run(command)
      in ["doctor"] then worktree_doctor
      else
        warn "Usage: brunch {activate|start <current-ref>|stop|restart|status|list|ports|watch|" \
             "port [service container-port]|logs [args]|run -- <cmd>|doctor|cleanup}"
        return 64
      end
      0
    end

    def with_state_lock
      FileUtils.mkdir_p(state_root)
      File.open(File.join(state_root, "lock"), "w") do |lock|
        lock.flock(File::LOCK_EX)
        data = state
        result = yield(data)
        save_state(data)
        result
      end
    end

    def with_worktree_lock(id)
      directory = File.join(state_root, "worktree-locks")
      FileUtils.mkdir_p(directory)
      File.open(File.join(directory, id), "w") do |lock|
        lock.flock(File::LOCK_EX)
        yield
      end
    end

    def worktree_identity(path)
      git_dir, status = Open3.capture2("git", "-C", path, "rev-parse", "--absolute-git-dir")
      abort "Not a Git worktree: #{path}" unless status.success?
      Digest::SHA256.hexdigest(File.realpath(git_dir.strip))[0, 16]
    end

    def canonical_worktree_path(path)
      File.join(File.realpath(File.dirname(path)), File.basename(path))
    rescue Errno::ENOENT
      File.expand_path(path)
    end

    def worktree_ref(path)
      branch, status = Open3.capture2("git", "-C", path, "symbolic-ref", "--quiet", "--short", "HEAD")
      head, head_status = Open3.capture2("git", "-C", path, "rev-parse", "HEAD")
      abort "Worktree has no commit: #{path}" unless head_status.success?
      [status.success? ? branch.strip : "detached-#{head.strip[0, 12]}", head.strip]
    end

    def worktree_manager(entry) = Managers.build(entry.fetch("configuration"))

    def current_worktree_entry(data, path = repo_root)
      id = worktree_identity(path)
      record = data.fetch("worktrees", {})[id]
      return [nil, nil] unless record

      [record, record.fetch("environments", {})[record["current"]]]
    end

    def worktree_port_for(id, data, manager, base: preferred_port, protocol: "tcp", host_ip: "", extra_reserved: [])
      reserved = (reserved_ports(data) + extra_reserved).to_set
      base = CLI::PORT_RANGE.begin unless CLI::PORT_RANGE.cover?(base)
      (base..CLI::PORT_RANGE.end).chain(CLI::PORT_RANGE.begin...base).find do |port|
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

    def auto_ports?(config) = config.fetch("ports") == "auto"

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
    rescue Psych::Exception => e
      raise CLI::ConfigurationError, "Could not parse rendered Compose configuration: #{e.message}"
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
          raise CLI::OperationError, "No Brunch environment in this worktree." unless entry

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

    def worktree_paths
      output, status = Open3.capture2("git", "worktree", "list", "--porcelain", "-z")
      abort "Could not list Git worktrees." unless status.success?
      output.split("\0").filter_map do |field|
        canonical_worktree_path(field.delete_prefix("worktree ")) if field.start_with?("worktree ")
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

    def record_deleted_branch(ref, oid)
      git = BranchSettlement.git_ancestor if ENV["BRUNCH_BRANCH_DELETION_HOOK"] == "1"
      token = BranchSettlement.token if git
      recorded = false
      with_state_lock do |data|
        records = data.fetch("worktrees", {}).values
        next unless records.any? { |record| record.fetch("environments", {}).key?(ref) }

        (data["deleted_branches"] ||= {})[ref] = git ? { "oid" => oid, "git" => git, "token" => token } : oid
        recorded = true
      end
      BranchSettlement.spawn_worker(repo_root, ref, token) if recorded && git
    rescue SystemCallError => e
      warn "Could not start branch cleanup worker: #{e.message}; cleanup will run on the next Brunch command."
    end

    def reconcile_deleted_branches
      pending = state.fetch("deleted_branches", {})
      return if pending.empty?

      pending.each_key { |ref| settle_deleted_branch(ref) }
    end

    def settle_deleted_branch(ref, expected_token = nil)
      if expected_token
        queued = state.fetch("deleted_branches", {})[ref]
        return unless queued.is_a?(Hash) && queued["token"] == expected_token

        BranchSettlement.wait_for(queued.fetch("git"))
      end
      directory = File.join(state_root, "branch-locks")
      FileUtils.mkdir_p(directory)
      File.open(File.join(directory, Digest::SHA256.hexdigest(ref)), "w") do |lock|
        lock.flock(File::LOCK_EX)
        pending = state.fetch("deleted_branches", {})[ref]
        next unless pending
        next if expected_token && (!pending.is_a?(Hash) || pending["token"] != expected_token)

        identity = pending["git"] if pending.is_a?(Hash)
        next if identity && BranchSettlement.running?(identity)

        oid = pending.is_a?(Hash) ? pending.fetch("oid") : pending
        refs = local_branch_refs
        unless refs.include?("refs/heads/#{ref}")
          renamed = renamed_branch(ref, oid, refs)
          next if renamed == :unknown

          renamed ? rename_branch_environments(ref, renamed, replace_existing: pending.is_a?(Hash)) : remove_branch_environments(ref)
        end
        with_state_lock do |data|
          current = data.fetch("deleted_branches", {})[ref]
          data.fetch("deleted_branches").delete(ref) if current == pending
        end
      end
    end

    def reconcile_missing_branches
      data = state
      names = data.fetch("worktrees", {}).values.flat_map { |record| record.fetch("environments", {}).keys }.uniq
      names -= data.fetch("deleted_branches", {}).keys
      names.reject! { |ref| ref.start_with?("detached-") }
      return if names.empty?

      refs = local_branch_refs
      names.each do |ref|
        next if refs.include?("refs/heads/#{ref}")

        renamed = renamed_branch(ref, nil, refs)
        next if renamed == :unknown

        renamed ? rename_branch_environments(ref, renamed, replace_existing: true) : remove_branch_environments(ref)
      end
    end

    def local_branch_refs
      output, status = Open3.capture2("git", "for-each-ref", "--format=%(refname)", "refs/heads")
      abort "Could not inspect local branches." unless status.success?

      output.lines.map(&:strip)
    end

    def renamed_branch(old_ref, old_oid, refs)
      missing_reflog = false
      full_ref = refs.find do |new_ref|
        output, status = Open3.capture2("git", "reflog", "show", "--format=%H %gs", new_ref)
        missing_reflog ||= !status.success?
        status.success? && output.lines.any? do |line|
          oid, message = line.split(" ", 2)
          (old_oid.nil? || oid == old_oid) && message.to_s.strip == "Branch: renamed refs/heads/#{old_ref} to #{new_ref}"
        end
      end
      return full_ref.delete_prefix("refs/heads/") if full_ref

      :unknown if missing_reflog
    end

    def rename_branch_environments(old_ref, new_ref, replace_existing: false)
      records = state.fetch("worktrees", {}).values
      return unless records.any? { |record| record.fetch("environments", {}).key?(old_ref) }

      remove_branch_environments(new_ref) if replace_existing
      state.fetch("worktrees", {}).each_key do |id|
        with_worktree_lock(id) do
          with_state_lock do |data|
            record = data.fetch("worktrees", {})[id]
            next unless record

            environments = record.fetch("environments", {})
            next unless environments.key?(old_ref) && !environments.key?(new_ref)

            entry = environments.delete(old_ref)
            entry["ref"] = new_ref
            environments[new_ref] = entry
            record["current"] = new_ref if record["current"] == old_ref
          end
        end
      end
    end

    def remove_branch_environments(ref)
      state.fetch("worktrees", {}).each_key do |id|
        with_worktree_lock(id) do
          record = state.fetch("worktrees", {})[id]
          entry = record&.fetch("environments", {})&.[](ref)
          next unless entry

          abort "Could not remove environment #{ref}." unless worktree_manager(entry).remove(entry)

          with_state_lock do |data|
            record = data.fetch("worktrees").fetch(id)
            record.fetch("environments").delete(ref)
            record["current"] = nil if record["current"] == ref
            data.fetch("worktrees").delete(id) if record.fetch("environments").empty?
          end
          puts "Removed Brunch environment for deleted branch #{ref}."
        end
      end
    end

    def worktree_status
      data = state
      record, current = current_worktree_entry(data)
      return puts "No Brunch environment in this worktree." unless current

      puts "#{current.fetch('ref')} (#{record.fetch('path')}): #{worktree_manager(current).status(current)}, http://127.0.0.1:#{current.fetch('port')}"
      print_port_mappings(current)
    end

    def worktree_ports
      data = state
      current_id = worktree_identity(repo_root)
      data.fetch("worktrees", {}).sort_by { |_id, record| record.fetch("path") }.each do |id, record|
        environments = record.fetch("environments", {})
        next if environments.empty?

        path = record.fetch("path")
        puts(id == current_id ? color("● #{path}", 32) : "○ #{path}")
        branches = environments.sort_by { |ref, _entry| [ref == record["current"] ? 0 : 1, ref] }
        branches.each_with_index do |(ref, entry), index|
          prefix = index == branches.length - 1 ? "  └─" : "  ├─"
          running = ref == record["current"] && entry["status"] == "running"
          unless running
            puts color("#{prefix} ○ #{ref}  #{port_label(entry)}", 90)
            next
          end

          puts "#{prefix} #{color("● #{ref}", 32)}  #{port_label(entry)}"
        end
      end
    end

    def worktree_watch
      raise CLI::OperationError, "brunch watch requires an interactive terminal." unless $stdout.tty?

      loop do
        print "\e[2J\e[H"
        worktree_ports
        puts "\nRefreshing every second. Press Ctrl-C to stop."
        $stdout.flush
        sleep 1
      end
    rescue Interrupt
      puts "\nStopped watching."
    end

    def worktree_port(service = nil, target = nil)
      _record, entry = current_worktree_entry(state)
      raise CLI::OperationError, "No Brunch environment in this worktree." unless entry

      return puts entry.fetch("port") unless service

      mapping = Array(entry["ports"]).find do |candidate|
        candidate["service"] == service && candidate["target"].to_s == target
      end
      raise CLI::OperationError, "No published port for #{service}:#{target}." unless mapping

      puts mapping.fetch("host")
    end

    def port_label(entry)
      mappings = Array(entry["ports"])
      return entry.fetch("port").to_s if mappings.empty?

      mappings.map { |mapping| "#{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')}→#{mapping.fetch('host')}" }.join(", ")
    end

    def print_port_mappings(entry)
      Array(entry["ports"]).each do |mapping|
        puts "  #{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')} → 127.0.0.1:#{mapping.fetch('host')}"
      end
    end

    def worktree_logs(arguments)
      _record, entry = current_worktree_entry(state)
      raise CLI::OperationError, "No Brunch environment in this worktree." unless entry

      worktree_manager(entry).logs(entry, *arguments)
    end

    def worktree_run(command)
      _record, entry = current_worktree_entry(state)
      raise CLI::OperationError, "No Brunch environment in this worktree." unless entry

      abort "Command failed: #{command.join(' ')}" unless system(worktree_manager(entry).environment(entry), *command,
                                                                 chdir: entry.fetch("snapshot"))
    end

    def worktree_doctor
      data = state
      ports = assigned_ports(data)
      paths = worktree_paths
      hooks_dir = git_output("rev-parse", "--git-path", "hooks")
      checks = {
        "Git worktree" => !worktree_identity(repo_root).empty?,
        "git-hooks-ext" => system("ghe", "--version", out: File::NULL, err: File::NULL),
        "Brunch hooks" => Hooks::EVENTS.all? do |event|
          path = File.join(hooks_dir, event)
          File.file?(path) && File.read(path).include?("Brunch::Hooks.dispatch")
        end,
        "Configuration" => !configuration.nil?,
        "Manager" => Managers.build(configuration).available?,
        "Unique ports" => ports.uniq.size == ports.size,
        "Port range" => ports.all? { |port| CLI::PORT_RANGE.cover?(port) },
        "Git worktree paths" => data.fetch("worktrees", {}).values.all? do |record|
          paths.include?(record.fetch("path"))
        end
      }
      checks.each { |name, passed| puts "#{passed ? 'OK' : 'FAIL'} #{name}" }
      abort "Brunch doctor found problems." unless checks.values.all?
    end
  end
end
