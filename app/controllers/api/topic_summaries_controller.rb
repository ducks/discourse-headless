# frozen_string_literal: true

module Api
  class TopicSummariesController < JsonApiKit::BaseController
    resource :topic_summaries

    before_action do
      raise Discourse::InvalidAccess if SiteSetting.login_required? && !current_user
      response.headers["Cache-Control"] = "private, no-store"
    end
  end
end
