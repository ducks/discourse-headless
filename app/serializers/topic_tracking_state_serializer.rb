# frozen_string_literal: true

class TopicTrackingStateSerializer < ApplicationSerializer
  attributes :data, :meta

  def data
    serializer = TopicTrackingStateItemSerializer.new(nil, scope: scope, root: false)
    # note we may have 1000 rows, avoiding serializer instansitation saves significant time
    # for 1000 rows this takes it down from 10ms to 3ms on a reasonably fast machine
    object.map do |item|
      serializer.object = item
      serializer.as_json
    end
  end

  def meta
    self.class.channel_positions(scope.user)
  end

  def self.channels_for(user)
    channels = [
      TopicTrackingState::LATEST_MESSAGE_BUS_CHANNEL,
      TopicTrackingState::RECOVER_MESSAGE_BUS_CHANNEL,
      TopicTrackingState::DELETE_MESSAGE_BUS_CHANNEL,
      TopicTrackingState::DESTROY_MESSAGE_BUS_CHANNEL,
      TopicTrackingState::NEW_MESSAGE_BUS_CHANNEL,
    ]
    if user
      channels << TopicTrackingState::UNREAD_MESSAGE_BUS_CHANNEL <<
        TopicTrackingState.unread_channel_key(user.id)
    end
    channels
  end

  def self.channel_positions(user)
    MessageBus.last_ids(*channels_for(user))
  end
end
