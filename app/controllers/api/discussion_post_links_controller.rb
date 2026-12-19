# frozen_string_literal: true

module Api
  class DiscussionPostLinksController < JsonApiKit::RelationshipsController
    include ForumApiAccess

    resource :discussions
    relationship :posts
  end
end
