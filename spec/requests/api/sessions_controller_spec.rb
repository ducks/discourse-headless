# frozen_string_literal: true

RSpec.describe "JSON:API current session", type: :request do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:category)
  fab!(:private_category) { Fabricate(:private_category, group: Group[:staff]) }

  let(:path) { "/api/sessions/current" }
  let(:headers) { { "Api-Version" => "2026-08-31", "Accept" => "application/vnd.api+json" } }

  def attributes
    JSON.parse(response.body).fetch("data").fetch("attributes")
  end

  it "provides a private guest snapshot with only visible categories" do
    get path, headers: headers
    expect(response.status).to eq(200), response.body.first(450)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(JSON.parse(response.body).dig("data", "links", "self")).to end_with(path)
    expect(attributes["currentUser"]).to be_nil
    expect(attributes.fetch("channelPositions")).to have_key("/latest")
    expect(attributes.fetch("channelPositions")).not_to have_key("/unread")
    expect(attributes.fetch("categories").pluck("id")).not_to include(private_category.id)
    card = attributes.fetch("categories").find { it["id"] == category.id }
    expect(card).to include("name" => category.name, "canCreateTopic" => false)
    expect(attributes.fetch("csrfToken")).to be_present
  end

  it "exposes only the signed-in viewer and their channel positions" do
    sign_in(user)
    get path, headers: headers
    expect(attributes.fetch("currentUser")).to eq("id" => user.id, "username" => user.username)
    expect(attributes.fetch("categories").pluck("id")).not_to include(private_category.id)
    expect(
      attributes.fetch("categories").find { it["id"] == category.id }.fetch("canCreateTopic"),
    ).to be(true)
    channel = "/notification/#{user.id}"
    expect(attributes.fetch("channelPositions")).to include(channel => MessageBus.last_id(channel))
    expect(attributes.fetch("channelPositions")).to have_key(
      TopicTrackingState.unread_channel_key(user.id),
    )
  end

  it "respects site-wide posting restrictions even for public categories" do
    SiteSetting.create_topic_allowed_groups = Group::AUTO_GROUPS[:trust_level_4]
    sign_in(user)
    get path, headers: headers
    expect(attributes.fetch("categories")).not_to be_empty
    expect(attributes.fetch("categories").pluck("canCreateTopic")).to all(eq(false))
  end

  it "reflects external login settings and rejects missing versions" do
    SiteSetting.enable_local_logins = false
    get path
    expect(response.status).to eq(400)
    get path, headers: headers
    expect(attributes.fetch("localLoginEnabled")).to eq(false)
  end

  it "allows sign-in on a private forum without leaking categories or activity" do
    SiteSetting.login_required = true
    get path, headers: headers.merge("Discourse-Logged-In" => "true")
    expect(response.headers["Discourse-Logged-Out"]).to eq("1")
    expect(attributes).to include(
      "loginRequired" => true,
      "categories" => [],
      "channelPositions" => {
      },
    )
    expect(attributes.fetch("csrfToken")).to be_present
    sign_in(user)
    get path, headers: headers
    expect(attributes.fetch("categories").pluck("id")).to include(category.id)
  end

  it "returns a sparse token that works for an actual protected write" do
    sign_in(user)
    ActionController::Base.allow_forgery_protection = true
    get path, headers: headers, params: { fields: { sessions: "csrfToken" } }
    expect(attributes.keys).to eq(["csrfToken"])
    post "/api/discussion-posts/#{Fabricate(:post).id}/like",
         headers: headers.merge("X-CSRF-Token" => attributes.fetch("csrfToken"))
    expect(response.status).to eq(204)
  ensure
    ActionController::Base.allow_forgery_protection = false
  end

  it "honors key scopes and omits session credentials for API clients" do
    limited = Fabricate(:bookmarks_calendar_user_api_key)
    get path, headers: headers.merge("User-Api-Key" => limited.key)
    expect(response.status).to eq(403)
    key = Fabricate(:readonly_user_api_key)
    get path, headers: headers.merge("User-Api-Key" => key.key)
    expect(attributes.dig("currentUser", "id")).to eq(key.user_id)
    expect(attributes["csrfToken"]).to be_nil
  end
end
