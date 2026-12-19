# frozen_string_literal: true

class DiscussionPostResource < JsonApiKit::Resource
  model Post
  type "discussion-posts"

  def self.liked_by(user)
    PostAction
      .where(user_id: user.id, post_action_type_id: PostActionType.types[:like])
      .where("post_actions.post_id = posts.id")
      .arel
      .exists
  end

  scope do |guardian|
    topics = DiscussionResource.scope_for(guardian).select("topics.id")
    posts =
      Post.where(topic_id: topics, post_type: Post.types[:regular], hidden: false).preload(:user)
    if guardian.authenticated?
      posts.select("posts.*", DiscussionPostResource.liked_by(guardian.user).as("liked"))
    else
      posts
    end
  end

  sort :post_number
  default_sort post_number: :asc
  page default: 20, max: 50

  attribute :topic_id
  attribute :post_number
  attribute :reply_to_post_number
  attribute :created_at
  attribute :user_id
  attribute(:username) { it.user&.username }
  attribute :cooked
  attribute :like_count
  attribute(:liked) { it.has_attribute?(:liked) && it.liked }
end
