# frozen_string_literal: true

RSpec.describe "JSON:API topic summaries", type: :request do
  fab!(:user)
  fab!(:category)
  fab!(:post) { Fabricate(:post, topic: Fabricate(:topic, category: category)) }

  let(:path) { "/api/topic-summaries" }
  let(:headers) { { "Api-Version" => "2026-08-31", "Accept" => "application/vnd.api+json" } }

  def document
    JSON.parse(response.body)
  end

  it "requires an API version and exposes the negotiated version to trusted clients" do
    get path
    expect(response.status).to eq(400)
    expect(document.fetch("errors").first.fetch("title")).to eq("Api-Version is required")

    global_setting :enable_cors, true
    global_setting :cors_origin, "https://reader.example.org"
    get path, headers: headers.merge("Origin" => "https://reader.example.org")
    expect(response.status).to eq(200)
    expect(response.headers["Api-Version"]).to eq(headers["Api-Version"])
    expect(response.headers["Access-Control-Expose-Headers"].split(", ")).to include("Api-Version")
  end

  it "includes a restricted topic for a member of its category group" do
    group = Fabricate(:group)
    group.add(user)
    restricted = Fabricate(:private_category, group: group)
    topic = Fabricate(:topic, category: restricted)
    Fabricate(:post, topic: topic)
    sign_in(user)
    get path, headers: headers, params: { filter: { categoryId: restricted.id } }
    expect(response.status).to eq(200)
    expect(document.fetch("data").sole.fetch("id")).to eq(topic.id.to_s)
  end

  it "returns feed cards with viewer-specific likes" do
    like = Fabricate(:post_action, post: post, user: user)
    post.topic.update_column(:excerpt, "A short introduction")
    get path, headers: headers
    expect(response.status).to eq(200)
    expect(response.media_type).to eq(JsonApiKit::Pagination::Profile::MEDIA_TYPE)
    expect(response.headers["Cache-Control"]).to include("no-store")
    card = document.fetch("data").find { it["id"] == post.topic_id.to_s }
    expect(card.fetch("type")).to eq("topic-summaries")
    expect(card.fetch("attributes")).to include(
      "title" => post.topic.title,
      "categoryId" => category.id,
      "firstPostId" => post.id,
      "username" => post.user.username,
      "excerpt" => "A short introduction",
      "opLiked" => false,
    )
    sign_in(user)
    get URI(card.dig("links", "self")).request_uri, headers: headers
    expect(response.status).to eq(200)
    expect(document.dig("data", "attributes", "opLiked")).to eq(true)
    like.trash!(user)
    get path, headers: headers
    updated = document.fetch("data").find { it["id"] == post.topic_id.to_s }
    expect(updated.dig("attributes", "opLiked")).to eq(false)
  end

  it "excludes restricted, unlisted, hidden and private content from both routes" do
    restricted = Fabricate(:topic, category: Fabricate(:private_category, group: Group[:staff]))
    unlisted = Fabricate(:topic, visible: false)
    message = Fabricate(:private_message_topic, recipient: user)
    [restricted, unlisted, message].each { |topic| Fabricate(:post, topic: topic) }
    hidden = Fabricate(:post, hidden: true).topic
    sign_in(user)
    get path, headers: headers
    expect(response.status).to eq(200)
    ids = document.fetch("data").pluck("id")
    expect(ids).to include(post.topic_id.to_s)
    [restricted, unlisted, message, hidden].each do |topic|
      expect(ids).not_to include(topic.id.to_s)
      get "#{path}/#{topic.id}", headers: headers
      expect(response.status).to eq(404)
    end
  end

  it "requires a session on private forums" do
    SiteSetting.login_required = true
    get path, headers: headers
    expect(response.status).to eq(403)
    expect(document).to have_key("errors")
    sign_in(user)
    get path, headers: headers
    expect(response.status).to eq(200)
  end

  it "pages a category by activity with a sparse fieldset" do
    older = Fabricate(:topic, category: category, bumped_at: 2.days.ago)
    Fabricate(:post, topic: older)
    Fabricate(:post)
    get path,
        headers: headers,
        params: {
          filter: {
            categoryId: category.id,
          },
          fields: {
            "topic-summaries" => "title",
          },
          page: {
            size: 1,
          },
        }
    expect(response.status).to eq(200)
    expect(document.fetch("data").sole.fetch("attributes")).to eq("title" => post.topic.title)
    get URI(document.dig("links", "next")).request_uri, headers: headers
    expect(document.fetch("data").sole.fetch("id")).to eq(older.id.to_s)
  end
end
