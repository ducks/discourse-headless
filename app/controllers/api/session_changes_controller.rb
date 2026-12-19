# frozen_string_literal: true

module Api
  # Keep the native session callbacks, rate limits and second-factor checks.
  class SessionChangesController < ::SessionController
    include JsonApiKit::EndpointController::Rendering
    include JsonApiKit::EndpointController::Negotiating
    include JsonApiKit::EndpointController::Versioning

    skip_before_action :check_xhr, only: :create
    allow_in_staff_writes_only_mode :create
    before_action :require_browser_session

    def create
      raise Discourse::InvalidAccess if cookies[:sso_payload].present?
      unless request.media_type == JsonApiKit::MediaType::JSON_API
        raise JsonApiKit::UnsupportedMediaType, "Send application/vnd.api+json."
      end
      resource = ForumSessionResource.new(guardian:, edition:)
      credentials = JsonApiKit::Request::Body.parse(request.raw_post, resource:).parameters
      allowed = %i[login password second_factor_method second_factor_token]
      if (credentials.keys - allowed).any? ||
           !%i[login password].all? { |key|
             credentials[key].is_a?(String) && credentials[key].present?
           }
        raise JsonApiKit::BadRequest, "Supply a login and password."
      end
      if credentials.key?(:second_factor_method) || credentials.key?(:second_factor_token)
        methods = [UserSecondFactor.methods[:totp], UserSecondFactor.methods[:backup_codes]]
        unless methods.include?(credentials[:second_factor_method]) &&
                 credentials[:second_factor_token].is_a?(String)
          raise JsonApiKit::BadRequest, "Supply an authenticator or backup code."
        end
      end
      self.params = ActionController::Parameters.new(credentials)
      super
    end

    private

    def require_browser_session
      response.headers["Cache-Control"] = "private, no-store"
      raise Discourse::InvalidAccess if is_api? || is_user_api?
      if request.query_string.present?
        raise JsonApiKit::BadRequest, "Session changes do not accept query parameters."
      end
    end

    def render_login_failure(payload)
      error = payload.with_indifferent_access
      detail = error[:error].presence || I18n.t("login.incorrect_username_email_or_password")
      render json: {
               errors: [
                 {
                   status: "403",
                   title: "Login failed",
                   detail:,
                   meta: {
                     secondFactorRequired: @second_factor_failure_payload.present?,
                     totpEnabled: !!error[:totp_enabled],
                     backupEnabled: !!error[:backup_enabled],
                   },
                 },
               ],
             },
             content_type: JsonApiKit::MediaType::JSON_API,
             status: :forbidden
    end

    def render_session_created(_user)
      head :no_content
    end

    def render_session_destroyed(_redirect_url)
      head :no_content
    end
  end
end
