# frozen_string_literal: true

class ForumSessionResource < JsonApiKit::Resource
  Snapshot =
    Data.define(:guardian, :csrf_token) do
      def id = "current"

      def login_required = SiteSetting.login_required?

      def local_login_enabled =
        SiteSetting.enable_local_logins && !SiteSetting.enable_discourse_connect

      def current_user
        return if guardian.anonymous?
        { id: guardian.user.id, username: guardian.user.username }
      end

      def categories
        return [] if login_required && guardian.anonymous?

        can_create = guardian.can_create?(Topic)
        Site
          .new(guardian)
          .categories
          .map do |category|
            {
              id: category[:id],
              name: category[:name],
              color: category[:color],
              topicCount: category[:topic_count],
              canCreateTopic:
                can_create && category[:permission] == CategoryGroup.permission_types[:full],
            }
          end
      end

      def channel_positions
        return {} if login_required && guardian.anonymous?

        positions = TopicTrackingStateSerializer.channel_positions(guardian.user)
        if guardian.authenticated?
          channel = "/notification/#{guardian.user.id}"
          positions[channel] = MessageBus.last_id(channel)
        end
        positions
      end
    end

  adapter JsonApiKit::Adapter
  model Snapshot
  type :sessions

  attribute :current_user
  attribute :login_required
  attribute :local_login_enabled
  attribute :channel_positions
  attribute :categories
  attribute :csrf_token
end
