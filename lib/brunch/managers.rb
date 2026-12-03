# frozen_string_literal: true

require "fileutils"
require "open3"
require "socket"

module Brunch
  module Managers
    class Base
      def initialize(configuration)
        @configuration = configuration
      end

      def available? = true

      def create(_entry) = true

      def resume(entry, &) = start(entry, &)

      def environment(entry)
        {
          "BRUNCH_REF" => entry.fetch("ref", ""),
          "BRUNCH_PORT" => entry.fetch("port").to_s,
          "BRUNCH_PROJECT" => entry.fetch("project"),
          "BRUNCH_SNAPSHOT" => entry.fetch("snapshot")
        }
      end

      def port_available?(port, protocol: "tcp", host_ip: "")
        address = host_ip.empty? ? "0.0.0.0" : host_ip
        family = address.include?(":") ? Socket::AF_INET6 : Socket::AF_INET
        type = protocol == "udp" ? Socket::SOCK_DGRAM : Socket::SOCK_STREAM
        socket = Socket.new(family, type, 0)
        socket.bind(Socket.sockaddr_in(port, address))
        socket.listen(1) if type == Socket::SOCK_STREAM
        true
      rescue Errno::EADDRINUSE, Errno::EACCES, Errno::EADDRNOTAVAIL, Errno::EAFNOSUPPORT, SocketError
        false
      ensure
        socket&.close
      end

      def stop(_entry) = true

      def status(_entry) = "unknown"

      def healthy?(_entry) = false

      def logs(_entry, *_arguments)
        warn "Logs are not supported by this manager."
        false
      end

      def reset(entry)
        return false unless stop(entry)

        remove_managed_files(entry)
        true
      end

      def remove(entry)
        return false unless stop(entry)

        remove_managed_files(entry)
        true
      end

      def remove_managed_files(entry)
        target = entry["source_type"] == "worktree" ? entry["control"] : entry.fetch("snapshot")
        FileUtils.rm_rf(target) if target
      end
    end

    class DockerCompose < Base
      def available?
        system("docker", "info", out: File::NULL, err: File::NULL)
      end

      def start(entry) = compose(entry, "up", "--detach", "--build", "--remove-orphans")

      def resume(entry)
        return false unless compose(entry, "start")

        # Compose can report success even when the application exits immediately.
        3.times do
          sleep 0.2
          return false unless healthy?(entry)
        end
        true
      end

      def status(entry)
        return "unavailable" unless available?

        healthy?(entry) ? "running" : "stopped"
      end

      def healthy?(entry)
        return false unless available?

        output, status = Open3.capture2(*compose_command(entry, "ps", "--status", "running", "--quiet"))
        status.success? && !output.strip.empty?
      end

      def logs(entry, *arguments)
        arguments = ["--tail", "100"] if arguments.empty?
        compose(entry, "logs", *arguments)
      end

      def render_compose(entry)
        output, error, status = Open3.capture3(environment(entry), *source_compose_command(entry, "config"), **source_compose_options(entry))
        return [output, nil] if status.success?

        [nil, error]
      end

      def port_available?(port, protocol: "tcp", host_ip: "")
        ports, = Open3.capture2(*ports_command)
        published = ports.scan(%r{([^,\s]+?):(\d+)->\d+/(tcp|udp)})
        return false if published.any? do |address, mapped_port, mapped_protocol|
          mapped_port.to_i == port && mapped_protocol == protocol && host_ip_conflict?(address, host_ip)
        end

        super
      end

      def stop(entry)
        available? && compose(entry, "stop")
      end

      def reset(entry)
        return false unless available? && compose(entry, "down", "--remove-orphans")

        remove_managed_files(entry)
        true
      end

      def remove(entry)
        return false unless available? && compose(entry, "down", "--volumes", "--remove-orphans")

        remove_managed_files(entry)
        true
      end

      private

      def host_ip_conflict?(bound, requested)
        return true if requested.empty? || %w[0.0.0.0 ::].include?(bound)

        bound == requested || (requested == "0.0.0.0" && !bound.include?(":")) || (requested == "::" && bound.include?(":"))
      end

      def compose_command(entry, *arguments)
        directory = compose_directory(entry)
        compose_file = entry.fetch("rendered_compose", File.join(directory, entry.fetch("compose_file")))
        ["docker", "compose", "--project-name", entry.fetch("project"), "--project-directory", directory, "--file",
         compose_file, *arguments]
      end

      def source_compose_command(entry, *arguments)
        directory = entry.fetch("snapshot")
        ["docker", "compose", "--project-name", entry.fetch("project"), "--project-directory", directory, "--file",
         File.join(directory, entry.fetch("compose_file")), *arguments]
      end

      def compose_options(_entry) = {}
      def source_compose_options(entry) = compose_options(entry)

      def compose_directory(entry)
        source = entry.fetch("snapshot")
        File.file?(File.join(source, entry.fetch("compose_file"))) ? source : entry.fetch("control", source)
      end

      def ports_command = ["docker", "ps", "--format", "{{.Ports}}"]

      def compose(entry, *arguments)
        system(environment(entry), *compose_command(entry, *arguments), **compose_options(entry))
      end
    end

    class PodmanCompose < DockerCompose
      def available?
        system("podman", "info", out: File::NULL, err: File::NULL)
      end

      def healthy?(entry)
        return false unless available?

        output, status = Open3.capture2("podman", "ps", "--filter",
                                        "label=com.docker.compose.project=#{entry.fetch('project')}", "--quiet")
        status.success? && !output.strip.empty?
      end

      private

      def compose_command(entry, *arguments)
        directory = compose_directory(entry)
        compose_file = entry.fetch("rendered_compose", File.join(directory, entry.fetch("compose_file")))
        ["podman", "compose", "-p", entry.fetch("project"), "-f", compose_file, *arguments]
      end

      def source_compose_command(entry, *arguments)
        directory = entry.fetch("snapshot")
        ["podman", "compose", "-p", entry.fetch("project"), "-f", File.join(directory, entry.fetch("compose_file")), *arguments]
      end

      def compose_options(entry) = { chdir: compose_directory(entry) }
      def source_compose_options(entry) = { chdir: entry.fetch("snapshot") }

      def ports_command = ["podman", "ps", "--format", "{{.Ports}}"]

      def compose(entry, *arguments)
        system(environment(entry), *compose_command(entry, *arguments), **compose_options(entry))
      end
    end

    class LocalProcess < Base
      STOP_WAIT_ATTEMPTS = 100

      def start(entry)
        log_directory = entry["source_type"] == "worktree" ? entry.fetch("control") : entry.fetch("snapshot")
        log_path = File.join(log_directory, ".brunch.log")
        entry["pid"] =
          Process.spawn(environment(entry), "sh", "-lc", @configuration.fetch("command"), chdir: entry.fetch("snapshot"),
                                                                                          out: [log_path, "a"], err: [log_path, "a"], pgroup: true)
        entry["log_path"] = log_path
        entry.delete("process_started")
        process = BranchSettlement.process_info(entry.fetch("pid"))
        valid_process = process && process.fetch(:group) == entry.fetch("pid") && !process.fetch(:state).start_with?("Z")
        entry["process_started"] = process.fetch(:started) if valid_process
        Process.detach(entry.fetch("pid"))
        yield entry if block_given?
        true
      end

      def stop(entry)
        pid = entry["pid"]
        return true unless pid

        process = BranchSettlement.process_info(pid)
        return process_absent?(pid) unless process
        return true if process.fetch(:state).start_with?("Z")
        return false unless entry["process_started"].is_a?(String)
        return !group_running?(pid) unless process.fetch(:started) == entry.fetch("process_started") && process.fetch(:group) == pid

        Process.kill("TERM", -pid)
        STOP_WAIT_ATTEMPTS.times do
          return true unless group_running?(pid)

          sleep 0.02
        end
        false
      rescue Errno::ESRCH
        true
      rescue Errno::EPERM
        false
      end

      def status(entry)
        return "running" if running?(entry)
        return "unknown" if entry["pid"] && !entry["process_started"] && !process_absent?(entry.fetch("pid"))

        "stopped"
      end

      def healthy?(entry) = running?(entry)

      def logs(entry, *arguments)
        return super unless arguments.empty?

        path = entry["log_path"]
        return super unless path && File.file?(path)

        puts File.readlines(path).last(100)
        true
      end

      private

      def running?(entry)
        pid = entry["pid"]
        return false unless pid && entry["process_started"].is_a?(String)

        process = BranchSettlement.process_info(pid)
        return false unless process

        process.fetch(:started) == entry.fetch("process_started") && process.fetch(:group) == pid &&
          !process.fetch(:state).start_with?("Z")
      end

      def process_absent?(pid)
        Process.kill(0, pid)
        false
      rescue Errno::ESRCH
        true
      rescue Errno::EPERM
        false
      end

      def group_running?(pid)
        Process.kill(0, -pid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end
    end

    # Runs project-provided commands, making Brunch compatible with tools such
    # as Podman, Kubernetes wrappers, Foreman, or custom process supervisors.
    class Command < Base
      def create(entry) = run("create", entry, optional: true)
      def start(entry) = run("start", entry)
      def stop(entry) = run("stop", entry)

      def remove(entry)
        return false unless stop(entry) && run("remove", entry)

        remove_managed_files(entry)
        true
      end

      def status(entry)
        if command?("status")
          run("status", entry) ? "running" : "stopped"
        else
          "unknown"
        end
      end

      def healthy?(entry)
        return false unless command?("health")

        run("health", entry)
      end

      def logs(entry, *arguments)
        return super unless command?("logs")

        run("logs", entry, arguments: arguments)
      end

      private

      def run(action, entry, optional: false, arguments: [])
        command = @configuration.fetch("commands")[action]
        return true if optional && !command

        abort "Missing commands.#{action} for the command manager." unless command
        directory = if File.directory?(entry.fetch("snapshot"))
                      entry.fetch("snapshot")
                    else
                      entry.fetch("control",
                                  entry.fetch("snapshot"))
                    end
        system(environment(entry), "sh", "-lc", command, "brunch", *arguments, chdir: directory)
      end

      def command?(action) = @configuration.fetch("commands").key?(action)
    end

    module_function

    def build(configuration)
      case configuration.fetch("manager")
      when "docker_compose" then DockerCompose.new(configuration)
      when "podman_compose" then PodmanCompose.new(configuration)
      when "local_process" then LocalProcess.new(configuration)
      when "command" then Command.new(configuration)
      else abort "Unknown Brunch manager: #{configuration.fetch('manager')}."
      end
    end
  end
end
