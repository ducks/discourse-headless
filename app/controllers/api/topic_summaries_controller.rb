# frozen_string_literal: true

module Api
  class TopicSummariesController < JsonApiKit::BaseController
    include ForumApiAccess

    resource :topic_summaries
  end
end
