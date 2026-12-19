# frozen_string_literal: true

module Api
  class DiscussionPostsController < JsonApiKit::BaseController
    include ForumApiAccess
    include DiscussionCreation

    resource :discussion_posts
    transition_action :like
    before_action :require_forum_user, only: %i[like unlike]

    def create
      attributes =
        creation_attributes(topic_id: Integer, raw: String, reply_to_post_number: Integer)
      topic = DiscussionResource.scope_for(guardian).find_by(id: attributes[:topic_id])
      raise Discourse::NotFound unless topic
      raise Discourse::InvalidAccess unless guardian.can_create?(Post, topic)

      if (number = attributes[:reply_to_post_number])
        parent =
          DiscussionPostResource.scope_for(guardian).find_by(
            topic_id: topic.id,
            post_number: number,
          )
        raise Discourse::NotFound unless parent && guardian.can_see?(parent)
      end

      publish_post(attributes) { |post| post }
    end

    def like
      result = PostActionCreator.like(current_user, visible_post)
      result.success? ? head(:no_content) : render_write_error(result)
    end

    def unlike
      result = PostActionDestroyer.destroy(current_user, visible_post, :like)
      result.success? ? head(:no_content) : render_write_error(result)
    end

    private

    def visible_post
      post = DiscussionPostResource.scope_for(guardian).find_by(id: service_params[:params][:id])
      raise Discourse::NotFound unless post && guardian.can_see?(post)
      post
    end
  end
end
