# frozen_string_literal: true

class TopicSummaryResource < JsonApiKit::Resource
  model Topic
  type "topic-summaries"

  scope do |guardian|
    topics = DiscussionResource.scope_for(guardian).preload(first_post: :user)

    if guardian.authenticated?
      topics.select("topics.*", DiscussionPostResource.liked_by(guardian.user).as("op_liked"))
    else
      topics
    end
  end

  sort :bumped_at
  sort :created_at
  sort :like_count
  default_sort bumped_at: :desc
  filter :category_id
  page default: 30, max: 50

  attribute :title
  attribute :category_id
  attribute :created_at
  attribute :bumped_at
  attribute :posts_count
  attribute :like_count
  attribute(:excerpt) { it.plain_text_excerpt }
  attribute(:username) { it.first_post.user&.username }
  attribute(:author_id) { it.first_post.user_id }
  attribute(:first_post_id) { it.first_post.id }
  attribute(:op_like_count) { it.first_post.like_count }
  attribute(:op_liked) { it.has_attribute?(:op_liked) && it.op_liked }
end
