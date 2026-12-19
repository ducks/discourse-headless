# frozen_string_literal: true

module Api
  class DiscussionPostsController < JsonApiKit::BaseController
    include ForumApiAccess

    resource :discussion_posts
  end
end
