# frozen_string_literal: true

module Api
  class EventPollsController < JsonApiKit::BaseController
    include ForumApiAccess

    resource EventPollResource
    allow_in_readonly_mode :create
    allow_when_archived :create

    def create
      unless request.media_type == JsonApiKit::MediaType::JSON_API
        raise JsonApiKit::UnsupportedMediaType, "Send application/vnd.api+json."
      end
      attributes = request_body.parameters
      client_id = attributes[:client_id]
      positions = attributes[:positions]
      unless client_id.is_a?(String) && client_id.match?(/\A[0-9a-f]{32}\z/) &&
               positions.is_a?(Hash) && positions.size.between?(1, 32) &&
               positions.values.all? { |value| value.is_a?(Integer) && value >= 0 }
        raise JsonApiKit::BadRequest, "Supply a client ID and up to 32 channel positions."
      end

      check_channels(positions.keys)
      subscriber =
        MessageBus::Client.new(
          client_id: client_id,
          site_id: MessageBus.site_id_lookup.call(request.env),
          user_id: MessageBus.user_id_lookup.call(request.env),
          group_ids: MessageBus.group_ids_lookup.call(request.env),
        )
      positions.each { |channel, position| subscriber.subscribe(channel, position) }
      events =
        subscriber.backlog.map do |message|
          { channel: message.channel, messageId: message.message_id, data: message.data }
        end
      render_document(EventPollResource::Batch.new(id: client_id, events: events))
    end

    private

    def check_channels(channels)
      allowed = TopicTrackingStateSerializer.channels_for(current_user)
      allowed << "/notification/#{current_user.id}" if current_user
      topics = channels - allowed
      return if topics.empty?

      ids =
        topics.map do |channel|
          raise Discourse::InvalidAccess unless channel.match?(%r{\A/topic/[1-9]\d{0,9}\z})
          channel.delete_prefix("/topic/").to_i
        end
      visible = DiscussionResource.scope_for(guardian).where(id: ids).count
      raise Discourse::InvalidAccess if visible != ids.size
    end
  end
end
