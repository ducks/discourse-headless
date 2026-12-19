# frozen_string_literal: true

class DiscussionResource < JsonApiKit::Resource
  model Topic
  type :discussions

  scope do |guardian|
    latest =
      TopicQuery.new(guardian.user, guardian: guardian).latest_results(
        limit: false,
        skip_ordering: true,
        visible: true,
        no_definitions: true,
      )
    Topic
      .where(id: latest.select(:id))
      .joins(:first_post)
      .where(posts: { hidden: false, post_type: Post.types[:regular] })
  end

  attribute :title
  attribute :category_id
  attribute :posts_count
  attribute :created_at
  attribute(:can_reply, readable: ->(guardian, topic) { guardian.can_create?(Post, topic) }) do
    true
  end

  has_many :posts, resource: DiscussionPostResource
  includes "posts"
end
