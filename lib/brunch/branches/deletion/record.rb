# frozen_string_literal: true

module Brunch
  module Branches
    module Deletion
      # Captures the queued Git event and its persisted format.
      Record = Struct.new(:ref, :value) do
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
