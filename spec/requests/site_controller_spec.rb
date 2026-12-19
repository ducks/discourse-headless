# frozen_string_literal: true

RSpec.describe SiteController do
  describe "#bootstrap" do
    it "returns typed public data without user state or shared caching" do
      get "/site/bootstrap.json"
      expect(response.status).to eq(200)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body).to include("version" => 1, "base_path" => Discourse.base_path)
      data = response.parsed_body.fetch("data")
      expect(data.fetch("siteSettings").fetch("title")).to eq(SiteSetting.title)
      expect(data.fetch("site")).to be_a(Hash)
      expect(data.fetch("isReadOnly")).to eq(false)
      expect(data.fetch("topicTrackingStateMeta").keys).to include("/latest")
      expect(data.fetch("topicTrackingStateMeta").keys).not_to include("/unread")
      expect(data.keys & %w[currentUser topicTrackingStates customHTML visiblePlugins]).to be_empty
    end

    it "signals a lost browser session without returning member data" do
      get "/site/bootstrap.json", headers: { "Discourse-Logged-In" => "true" }
      expect(response.headers["Discourse-Logged-Out"]).to eq("1")
      expect(response.parsed_body.fetch("data")).not_to have_key("currentUser")
    end

    it "respects user key scopes and revocation" do
      limited = Fabricate(:bookmarks_calendar_user_api_key)
      get "/site/bootstrap.json", headers: { HTTP_USER_API_KEY: limited.key }
      expect(response.status).to eq(403)

      key = Fabricate(:readonly_user_api_key)
      headers = { HTTP_USER_API_KEY: key.key }
      get "/site/bootstrap.json", headers: headers
      expect(response.parsed_body.dig("data", "currentUser", "id")).to eq(key.user_id)
      post "/message-bus/client/poll?dlp=t", headers: headers
      expect(response.status).to eq(403)
      key.update!(revoked_at: Time.zone.now)
      get "/site/bootstrap.json", headers: headers
      expect(response.status).to eq(403)
    end

    it "protects login-required forums" do
      SiteSetting.login_required = true
      get "/site/bootstrap.json"
      expect(response.status).to eq(403)
      expect(response.parsed_body).not_to have_key("data")
    end

    it "lets a member resume from the snapshot without exposing private updates to others" do
      user = Fabricate(:user)
      sign_in(user)
      get "/site/bootstrap.json"
      expect(response.status).to eq(200)
      data = response.parsed_body.fetch("data")
      expect(data.fetch("currentUser")).to include("id" => user.id)
      expect(data.fetch("topicTrackingStates")).to be_an(Array)
      expect(data).not_to have_key("visiblePlugins")
      channel = TopicTrackingState.unread_channel_key(user.id)
      position = data.fetch("topicTrackingStateMeta").fetch(channel)
      notifications = "/notification/#{user.id}"
      cursor = data.fetch("currentUser").fetch("notification_channel_position")
      notice = { "unread_notifications" => 3 }
      MessageBus.publish(notifications, notice, user_ids: [user.id])
      event = { "topic_id" => 456, "message_type" => "unread" }
      id = MessageBus.publish(channel, event, user_ids: [user.id])

      post "/message-bus/#{SecureRandom.hex}/poll?dlp=t",
           params: {
             channel => position,
             notifications => cursor,
           }
      expect(response.parsed_body).to include(
        include("channel" => notifications, "data" => notice),
        include("channel" => channel, "message_id" => id, "data" => event),
      )

      sign_in(Fabricate(:user))
      post "/message-bus/#{SecureRandom.hex}/poll?dlp=t",
           params: {
             channel => position,
             notifications => cursor,
           }
      expect(response.parsed_body.pluck("data")).not_to include(event)
      expect(response.parsed_body.pluck("data")).not_to include(notice)
    end

    it "negotiates browser API requests for trusted origins only" do
      global_setting :enable_cors, true
      global_setting :cors_origin, "https://app.example.org/, https://reader.example.org"
      headers = {
        "Origin" => "https://app.example.org",
        "Access-Control-Request-Method" => "PATCH",
        "Access-Control-Request-Headers" => "Api-Version, Discourse-Logged-In",
      }
      options "/site/bootstrap.json", headers: headers
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(headers["Origin"])
      expect(response.headers["Access-Control-Allow-Methods"]).to include("PATCH")
      expect(response.headers["Access-Control-Allow-Headers"]).to include(
        "Api-Version",
        "Discourse-Logged-In",
      )
      expect(response.headers["Vary"]).to include("Origin")

      get "/site/bootstrap.json", headers: { "Origin" => "https://reader.example.org" }
      expect(response.headers["Access-Control-Expose-Headers"]).to include(
        "Discourse-Logged-Out",
        "Discourse-Readonly",
        "Discourse-Xhr-Redirect",
      )
      options "/site/bootstrap.json",
              headers: headers.merge("Origin" => "https://untrusted.example.org")
      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
    end
  end

  describe "#site" do
    fab!(:staff_group) { Group[:staff] }
    fab!(:private_category) { Fabricate(:private_category, group: staff_group) }
    fab!(:public_category, :category)

    # Tags anonymous users are allowed to see.
    fab!(:visible_tag) do
      Fabricate(:tag, name: "visible-tag", description: "visible tag description")
    end
    fab!(:public_category_tag) do
      Fabricate(:tag, name: "public-category-tag", description: "public category tag description")
    end

    # Tags anonymous users must not see, one per restriction mechanism.
    fab!(:category_restricted_tag) do
      Fabricate(
        :tag,
        name: "category-restricted-tag",
        description: "category restricted tag description",
      )
    end
    fab!(:category_tag_group_restricted_tag) do
      Fabricate(
        :tag,
        name: "category-tag-group-restricted-tag",
        description: "category tag group restricted tag description",
      )
    end
    fab!(:permission_restricted_tag) do
      Fabricate(
        :tag,
        name: "permission-restricted-tag",
        description: "permission restricted tag description",
      )
    end

    fab!(:category_restricted_tag_group) do
      Fabricate(:tag_group, tags: [category_tag_group_restricted_tag])
    end
    fab!(:staff_tag_group) do
      Fabricate(
        :tag_group,
        permissions: {
          "staff" => 1,
        },
        tag_names: [permission_restricted_tag.name],
      )
    end

    before do
      CategoryTag.create!(category: public_category, tag: public_category_tag)
      CategoryTag.create!(category: private_category, tag: category_restricted_tag)
      CategoryTagGroup.create!(category: private_category, tag_group: category_restricted_tag_group)

      SiteSetting.default_navigation_menu_tags = [
        visible_tag,
        public_category_tag,
        category_restricted_tag,
        category_tag_group_restricted_tag,
        permission_restricted_tag,
      ].map(&:name).join("|")
    end

    it "serializes only the tags anonymous users are allowed to see" do
      get "/site.json"

      expect(response.status).to eq(200)
      serialized_tags = response.parsed_body.fetch("anonymous_default_navigation_menu_tags")
      expect(
        serialized_tags.map { |serialized_tag| serialized_tag.values_at("name", "description") },
      ).to contain_exactly(
        [visible_tag.name, visible_tag.description],
        [public_category_tag.name, public_category_tag.description],
      )
    end

    it "localizes extensionless requests from clients classified as crawlers" do
      SiteSetting.allowed_user_locales = "all"
      SiteSetting.set_locale_from_param = true
      SiteSetting.set_locale_from_accept_language_header = true
      SiteSetting.content_localization_enabled = true
      SiteSetting.content_localization_crawler_param = true
      SiteSetting.content_localization_supported_locales = "ja"

      get "/site",
          headers: {
            "HTTP_USER_AGENT" => "curl/8.0",
            "HTTP_ACCEPT" => "*/*",
            "HTTP_ACCEPT_LANGUAGE" => "ja",
          }

      spam = response.parsed_body["post_action_types"].find { |type| type["name_key"] == "spam" }
      expect(spam["name"]).to eq(I18n.t("post_action_types.spam.title", locale: :ja))
      expect(spam["name"]).not_to eq(I18n.t("post_action_types.spam.title", locale: :en))
    end
  end

  describe "#basic_info" do
    it "is visible always even for sites requiring login" do
      upload = Fabricate(:upload)

      SiteSetting.login_required = true
      SiteSetting.title = "Hammer Time"
      SiteSetting.site_description = "A time for Hammer"
      SiteSetting.logo = upload
      SiteSetting.logo_small = upload
      SiteSetting.apple_touch_icon = upload
      SiteSetting.mobile_logo = upload
      SiteSetting.include_in_discourse_discover = true
      Theme.clear_default!

      get "/site/basic-info.json"
      json = response.parsed_body

      expected_url = UrlHelper.absolute(upload.url)

      expect(json["title"]).to eq("Hammer Time")
      expect(json["description"]).to eq("A time for Hammer")
      expect(json["logo_url"]).to eq(expected_url)
      expect(json["apple_touch_icon_url"]).to eq(expected_url)
      expect(json["logo_small_url"]).to eq(expected_url)
      expect(json["mobile_logo_url"]).to eq(expected_url)
      expect(json["header_primary_color"]).to eq("333")
      expect(json["header_background_color"]).to eq("fff")
      expect(json["login_required"]).to eq(true)
      expect(json["locale"]).to eq("en")
      expect(json["include_in_discourse_discover"]).to eq(true)
    end

    it "includes false values for include_in_discourse_discover and login_required" do
      SiteSetting.include_in_discourse_discover = false
      SiteSetting.login_required = false

      get "/site/basic-info.json"
      json = response.parsed_body

      expect(json["include_in_discourse_discover"]).to eq(false)
      expect(json["login_required"]).to eq(false)
    end
  end

  describe "#banner" do
    fab!(:admin)
    fab!(:group)
    fab!(:private_category) { Fabricate(:private_category, group: group) }

    before { ApplicationLayoutPreloader.banner_json_cache.clear }
    after { ApplicationLayoutPreloader.banner_json_cache.clear }

    it "does not expose banner content from a read-restricted category to anonymous users" do
      topic = Fabricate(:topic, category: private_category, archetype: Archetype.banner)
      Fabricate(:post, topic: topic, raw: "secret banner content")

      get "/site/banner.json"
      expect(response.status).to eq(200)
      json = response.parsed_body
      expect(json).to eq({})
    end

    it "does not expose banner content from a read-restricted category to regular users" do
      user = Fabricate(:user)
      topic = Fabricate(:topic, category: private_category, archetype: Archetype.banner)
      Fabricate(:post, topic: topic, raw: "secret banner content")

      sign_in(user)
      get "/site/banner.json"
      expect(response.status).to eq(200)
      json = response.parsed_body
      expect(json).to eq({})
    end

    it "does not expose banner content from a topic whose category was deleted" do
      topic = Fabricate(:topic, category: private_category, archetype: Archetype.banner)
      Fabricate(:post, topic: topic)
      private_category.destroy!

      get "/site/banner.json"
      expect(response.status).to eq(200)
      expect(response.parsed_body).to eq({})
    end
  end

  describe "#emoji" do
    fab!(:custom_emoji)

    it "returns the custom emoji" do
      get "/site/emoji.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body).to contain_exactly(
        a_hash_including("name" => custom_emoji.name, "url" => custom_emoji.upload.url),
      )
    end
  end

  describe "#statistics" do
    after { DiscoursePluginRegistry.reset! }

    it "is visible for sites requiring login" do
      SiteSetting.login_required = true
      SiteSetting.share_anonymized_statistics = true

      get "/site/statistics.json"
      json = response.parsed_body

      expect(response.status).to eq(200)
      expect(json["topics_count"]).to be_present
      expect(json["posts_count"]).to be_present
      expect(json["users_count"]).to be_present
      expect(json["topics_7_days"]).to be_present
      expect(json["topics_30_days"]).to be_present
      expect(json["posts_7_days"]).to be_present
      expect(json["posts_30_days"]).to be_present
      expect(json["users_7_days"]).to be_present
      expect(json["users_30_days"]).to be_present
      expect(json["active_users_7_days"]).to be_present
      expect(json["active_users_30_days"]).to be_present
      expect(json["likes_count"]).to be_present
      expect(json["likes_7_days"]).to be_present
      expect(json["likes_30_days"]).to be_present
      expect(json["participating_users_7_days"]).to be_present
      expect(json["participating_users_30_days"]).to be_present
    end

    it "is not visible if site setting share_anonymized_statistics is disabled" do
      SiteSetting.share_anonymized_statistics = false

      get "/site/statistics.json"
      expect(response).to redirect_to "/"
    end

    it "returns exposable stats only" do
      Discourse.redis.del(About.stats_cache_key)

      SiteSetting.login_required = true
      SiteSetting.share_anonymized_statistics = true

      plugin = Plugin::Instance.new
      plugin.register_stat("private_stat", expose_via_api: false) do
        { :last_day => 1, "7_days" => 2, "30_days" => 3, :count => 4 }
      end
      plugin.register_stat("exposable_stat", expose_via_api: true) do
        { :last_day => 11, "7_days" => 12, "30_days" => 13, :count => 14 }
      end

      get "/site/statistics.json"
      json = response.parsed_body

      expect(json["exposable_stat_last_day"]).to be(11)
      expect(json["exposable_stat_7_days"]).to be(12)
      expect(json["exposable_stat_30_days"]).to be(13)
      expect(json["exposable_stat_count"]).to be(14)
      expect(json["private_stat_last_day"]).not_to be_present
      expect(json["private_stat_7_days"]).not_to be_present
      expect(json["private_stat_30_days"]).not_to be_present
      expect(json["private_stat_count"]).not_to be_present
    end
  end
end
