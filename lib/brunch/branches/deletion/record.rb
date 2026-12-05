# frozen_string_literal: true

require "json"

module Brunch
  module Branches
    module Deletion
      # Captures the queued Git event and its persisted format.
      class Record
        attr_reader :ref, :value

        def initialize(ref:, value:)
          @ref = ref.dup.freeze
          @value = JSON.parse(JSON.generate(value), freeze: true)
          freeze
        end

        def ==(other) = other.instance_of?(self.class) && [ref, value] == [other.ref, other.value]
        alias eql? ==

        def hash = [self.class, ref, value].hash

        def queued? = value.is_a?(Hash)
        def details = queued? ? value : { "oid" => value }
        def identity = details["git"]
        def oid = details.fetch("oid")
        def token = details["token"]

        def running?(settlement)
          git = identity
          git && settlement.running?(git)
        end

        def clear_from(data)
          data.fetch("deleted_branches", {}).delete_if { |key, pending| key == ref && pending == value }
        end
      end
    end
  end
end
