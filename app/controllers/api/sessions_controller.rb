# frozen_string_literal: true

module Api
  class SessionsController < JsonApiKit::BaseController
    resource ForumSessionResource

    def show
      response.headers["Cache-Control"] = "private, no-store"
      if Auth::DefaultCurrentUserProvider.html_layout_disallowed?(request.env)
        raise Discourse::InvalidAccess
      end

      if !current_user && request.headers["Discourse-Logged-In"].present?
        response.headers["Discourse-Logged-Out"] = "1"
      end

      token = form_authenticity_token unless is_api? || is_user_api?
      render_document(ForumSessionResource::Snapshot.new(guardian:, csrf_token: token))
    end
  end
end
