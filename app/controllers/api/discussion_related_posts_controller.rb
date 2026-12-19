# frozen_string_literal: true

module Api
  class DiscussionRelatedPostsController < JsonApiKit::RelatedResourcesController
    include ForumApiAccess

    resource :discussions
    relationship :posts
  end
end
