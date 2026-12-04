# frozen_string_literal: true

module Brunch
  module Ports
    # Reads the resolved Compose model produced by `compose config` and changes
    # only published host ports. Keeping this separate from the source YAML lets
    # Brunch use existing Compose projects without asking them to add variables.
    # Parser helpers share service and port inputs without needing a value object.
    # :reek:DataClump
    module ComposeMappings
      PORT_RANGE = (1..65_535)

      module_function

      def extract(document)
        services = services_in(document)
        services.flat_map { |service, definition| extract_service(service, definition) }
      end

      def services_in(document)
        services = document.fetch("services", {})
        raise Brunch::Runtime::Errors::ConfigurationError, "Compose config must contain a services mapping." unless services.is_a?(Hash)

        services
      end

      def extract_service(service, definition)
        return [] unless definition.is_a?(Hash)

        Array(definition["ports"]).filter_map { |port| published_mapping(service, port) }
      end

      def rewrite(document, assignments)
        indexed = assignments.to_h { |assignment| [key(assignment), assignment.fetch("host")] }
        document.fetch("services", {}).each { |service, definition| rewrite_service(service, definition, indexed) }
        document
      end

      def rewrite_service(service, definition, indexed)
        return unless definition.is_a?(Hash)

        definition["ports"] = Array(definition["ports"]).map { |port| rewrite_service_port(service, port, indexed) }
      end

      def rewrite_service_port(service, port, indexed)
        mapping = published_mapping(service, port)
        return port unless mapping

        rewrite_port(port, mapping, indexed.fetch(key(mapping)))
      end

      def key(mapping)
        [mapping.fetch("service"), mapping.fetch("target"), mapping.fetch("protocol"), mapping.fetch("host_ip"),
         mapping.fetch("published")]
      end

      def published_mapping(service, port)
        return short_mapping(service, port) if port.is_a?(String)

        long_mapping(service, port)
      end

      def long_mapping(service, port)
        raise Brunch::Runtime::Errors::ConfigurationError, "Unsupported Compose port for #{service}." unless port.is_a?(Hash)

        published_value = port["published"]
        return unless port.key?("published") && !published_value.to_s.empty?

        long_mapping_values(service, port, published_value)
      end
      private_class_method :published_mapping

      def long_mapping_values(service, port, published_value)
        { "service" => service.to_s, "target" => integer(port["target"], "container port for #{service}"),
          "protocol" => validated_protocol(port.fetch("protocol", "tcp"), service),
          "host_ip" => port.fetch("host_ip", "").to_s,
          "published" => integer(published_value, "published host port for #{service}") }
      end

      def validated_protocol(protocol, service)
        raise Brunch::Runtime::Errors::ConfigurationError, "Unsupported protocol #{protocol.inspect} for #{service}." unless %w[tcp udp].include?(protocol)

        protocol
      end

      def rewrite_port(port, mapping, host)
        return port.merge("published" => host) if port.is_a?(Hash)

        rewrite_short_port(mapping, host)
      end

      def rewrite_short_port(mapping, host)
        value = [mapping.fetch("host_ip"), host, mapping.fetch("target")].reject { |part| part == "" }.join(":")
        protocol = mapping.fetch("protocol")
        protocol == "tcp" ? value : "#{value}/#{protocol}"
      end
      private_class_method :rewrite_port

      def short_mapping(service, port)
        parts, protocol = parsed_short_port(service, port)
        target, published, host_ip = short_port_parts(parts, service)
        normalized_protocol = validated_protocol(protocol || "tcp", service)

        { "service" => service.to_s, "target" => target, "protocol" => normalized_protocol,
          "host_ip" => host_ip, "published" => published }
      end
      private_class_method :short_mapping

      def parsed_short_port(service, port)
        value, protocol = port.split("/", 2)
        parts = value.split(":")
        raise Brunch::Runtime::Errors::ConfigurationError, "Unsupported Compose port for #{service}: #{port.inspect}." unless (2..3).cover?(parts.length)

        [parts, protocol]
      end

      def short_port_parts(parts, service)
        target_value, published_value, host_ip = parts.reverse
        target = integer(target_value, "container port for #{service}")
        published = integer(published_value, "published host port for #{service}")
        [target, published, host_ip.to_s]
      end

      def integer(value, description)
        port = Integer(value, exception: false)
        return port if port && PORT_RANGE.cover?(port)

        invalid_port!(value, description)
      end
      private_class_method :integer

      def invalid_port!(value, description)
        raise Brunch::Runtime::Errors::ConfigurationError, "Invalid #{description}: #{value.inspect}."
      end
    end
  end
end
