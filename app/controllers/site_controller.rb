# frozen_string_literal: true

class SiteController < ApplicationController
  layout false
  skip_before_action :preload_json, :check_xhr
  skip_before_action :redirect_to_login_if_required,
                     :redirect_to_profile_if_required,
                     only: %w[basic_info statistics]

  def site
    render json: Site.json_for(guardian)
  end

  def bootstrap
    raise Discourse::NotFound unless request.format.json?
    if Auth::DefaultCurrentUserProvider.html_layout_disallowed?(request.env)
      raise Discourse::InvalidAccess
    end

    response.headers["Cache-Control"] = "private, no-store"
    if !current_user && request.headers["Discourse-Logged-In"].present?
      response.headers["Discourse-Logged-Out"] = "1"
    end
    guest_positions = TopicTrackingStateSerializer.channel_positions(nil) unless current_user
    data =
      @application_layout_preloader
        .preloaded_data
        .except("customHTML")
        .transform_values { |value| JSON.parse(value) }
    data["topicTrackingStateMeta"] = guest_positions if guest_positions
    render json: {
             version: 1,
             base_url: Discourse.base_url,
             base_path: Discourse.base_path,
             locale: I18n.locale,
             data: data,
           }
  end

  def settings
    render json: SiteSetting.client_settings_json
  end

  def custom_html
    render json: @application_layout_preloader.custom_html_json
  end

  def banner
    render json: @application_layout_preloader.banner_json
  end

  def emoji
    render json: @application_layout_preloader.custom_emoji
  end

  def basic_info
    results = {
      logo_url: UrlHelper.absolute(SiteSetting.site_logo_url),
      logo_small_url: UrlHelper.absolute(SiteSetting.site_logo_small_url),
      apple_touch_icon_url: UrlHelper.absolute(SiteSetting.site_apple_touch_icon_url),
      favicon_url: UrlHelper.absolute(SiteSetting.site_favicon_url),
      title: SiteSetting.title,
      description: SiteSetting.site_description,
      header_primary_color: ColorScheme.hex_for_name("header_primary") || "333333",
      header_background_color: ColorScheme.hex_for_name("header_background") || "ffffff",
      login_required: SiteSetting.login_required,
      locale: SiteSetting.default_locale,
      include_in_discourse_discover: SiteSetting.include_in_discourse_discover,
    }

    if mobile_logo_url = SiteSetting.site_mobile_logo_url.presence
      results[:mobile_logo_url] = UrlHelper.absolute(mobile_logo_url)
    end

    # this info is always available cause it can be scraped from a 404 page
    render json: results
  end

  def statistics
    return redirect_to path("/") unless SiteSetting.share_anonymized_statistics?
    render json: About.fetch_cached_stats
  end
end
