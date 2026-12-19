# frozen_string_literal: true

class Discourse::Cors
  ORIGINS_ENV = "Discourse_Cors_Origins"

  REQUEST_HEADERS =
    "Content-Type, Cache-Control, X-Requested-With, X-CSRF-Token, Discourse-Present, Discourse-Logged-In, User-Api-Key, User-Api-Client-Id, Authorization, Api-Version"
  RESPONSE_HEADERS =
    "Api-Version, Auth-Api-Version, Auth-Api-Device-Code, Retry-After, Discourse-Logged-Out, Discourse-Readonly, Discourse-Xhr-Redirect"

  def initialize(app, options = nil)
    @app = app
  end

  def self.origins
    return unless GlobalSetting.enable_cors
    origins = GlobalSetting.cors_origin.to_s.split(",") + SiteSetting.cors_origins.to_s.split("|")
    origins.map { |origin| origin.strip.chomp("/") }.reject(&:blank?).presence
  end

  def call(env)
    return @app.call(env) unless GlobalSetting.enable_cors || GlobalSetting.cdn_url
    cors_origins = Discourse::Cors.origins

    if env["REQUEST_METHOD"] == "OPTIONS" && env["HTTP_ACCESS_CONTROL_REQUEST_METHOD"]
      return 200, Discourse::Cors.apply_headers(cors_origins, env, {}), []
    end

    env[Discourse::Cors::ORIGINS_ENV] = cors_origins if cors_origins

    status, headers, body = @app.call(env)
    headers ||= {}

    Discourse::Cors.apply_headers(cors_origins, env, headers)

    [status, headers, body]
  end

  def self.apply_headers(cors_origins, env, headers)
    if headers["Access-Control-Allow-Origin"]
      # Already configured. Probably by ApplicationController#apply_cdn_headers
    elsif cors_origins
      origin = env["HTTP_ORIGIN"]
      headers["Vary"] = (headers["Vary"].to_s.split(/, */) | ["Origin"]).join(", ")
      return headers if origin && !cors_origins.include?(origin)

      headers["Access-Control-Allow-Origin"] = origin || cors_origins.first
      headers["Access-Control-Allow-Headers"] = REQUEST_HEADERS
      if env["REQUEST_METHOD"] != "OPTIONS"
        headers["Access-Control-Expose-Headers"] = [
          headers["Access-Control-Expose-Headers"],
          RESPONSE_HEADERS,
        ].compact.join(", ")
      end
      headers["Access-Control-Allow-Credentials"] = "true"
      headers["Access-Control-Allow-Methods"] = "POST, PUT, PATCH, GET, HEAD, OPTIONS, DELETE"
      headers["Access-Control-Max-Age"] = "7200"
    end

    headers
  end
end

Rails.configuration.middleware.insert_before ActionDispatch::Flash, Discourse::Cors
