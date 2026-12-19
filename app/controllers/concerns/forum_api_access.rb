# frozen_string_literal: true

module ForumApiAccess
  extend ActiveSupport::Concern

  included do
    before_action do
      response.headers["Cache-Control"] = "private, no-store"
      raise Discourse::InvalidAccess if SiteSetting.login_required? && !current_user
    end
  end
end
