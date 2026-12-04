# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"
require_relative "../../../lib/brunch"

class ConfigurationTest < Minitest::Test
  def test_configuration_defaults_and_validates_supported_keys
    Dir.mktmpdir("brunch-config-test") do |root|
      configuration = Brunch::Configuration.new
      default = configuration.load(root)
      assert_equal "docker_compose", default.fetch("manager")
      assert_equal 3000, default.fetch("preferred_port")
      assert_equal "manual", default.fetch("ports")
      refute default.key?("mode")
      File.write(File.join(root, "brunch.yml"), "")
      assert_equal default, configuration.load(root)
      File.write(File.join(root, "brunch.yml"), "manager: command\npreferred_port: 4000\ncommands:\n  start: 'true'\n  stop: 'true'\n  remove: 'true'\n")
      assert_equal 4000, configuration.load(root).fetch("preferred_port")
      assert_equal "command", configuration.load(root).fetch("manager")

      invalid = [
        "false\n", "true\n", "0\n", "hello\n", "- invalid\n", "mode: branches\n", "port_mode: shared\n", "lifecycle: active_only\n",
        "shared_port: 3000\n", "ports: automatic\n", "preferred_port: 0\n", "preferred_port: 49152\n",
        "preferred_port: '3000'\n", "manager: missing\n", "compose_file: ''\n",
        "manager: local_process\n", "manager: command\n", "manager: command\ncommands: []\n",
        "manager: command\ncommands:\n  start: 'true'\n  stop: 'true'\n  remove: 'true'\n  typo: 'true'\n",
        "manager: command\ncommands:\n  start: ''\n  stop: 'true'\n  remove: 'true'\n",
        "manager: command\ncommands:\n  start: 'true'\n  stop: 'true'\n  remove: 'true'\n  health: false\n"
      ]
      invalid.each do |contents|
        File.write(File.join(root, "brunch.yml"), contents)
        assert_raises(Brunch::CLI::ConfigurationError) { configuration.load(root) }
      end
      File.write(File.join(root, "brunch.yml"), "manager: podman_compose\nports: auto\n")
      assert_equal "auto", configuration.load(root).fetch("ports")
      File.write(File.join(root, "brunch.yml"), "manager: command\nports: auto\ncommands:\n  start: 'true'\n  stop: 'true'\n  remove: 'true'\n")
      assert_raises(Brunch::CLI::ConfigurationError) { configuration.load(root) }
      File.write(File.join(root, "brunch.yml"), "preferred_port: [\n")
      error = assert_raises(Brunch::CLI::ConfigurationError) { configuration.load(root) }
      assert_includes error.message, "Invalid brunch.yml"
    end
  end
end
