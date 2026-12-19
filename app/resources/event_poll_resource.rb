# frozen_string_literal: true

class EventPollResource < JsonApiKit::Resource
  Batch = Data.define(:id, :events)
  adapter JsonApiKit::Adapter
  model Batch
  addressable false
  type "event-polls"
  attribute :events
end
