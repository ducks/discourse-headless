# frozen_string_literal: true

RSpec.describe "JSON:API discussions", type: :request do
  fab!(:user)
  fab!(:topic)
  fab!(:first_post) { Fabricate(:post, topic:) }
  fab!(:reply) { Fabricate(:post, topic:, reply_to_post_number: 1) }

  let(:path) { "/api/discussions/#{topic.id}" }
  let(:headers) { { "Api-Version" => "2026-08-31", "Accept" => "application/vnd.api+json" } }

  def document
    JSON.parse(response.body)
  end

  it "returns the discussion, ordered posts and replay position together" do
    Fabricate(:post_action, post: reply, user:)
    sign_in(user)
    get path, headers: headers, params: { include: "posts" }
    expect(response.status).to eq(200), response.body.first(600)
    expect(document.dig("data", "attributes")).to include(
      "title" => topic.title,
      "canReply" => true,
    )
    expect(document.dig("meta", "messageBusLastId")).to eq(MessageBus.last_id("/topic/#{topic.id}"))
    posts = document.fetch("included")
    expect(posts.pluck("id")).to eq([first_post.id, reply.id].map(&:to_s))
    expect(posts.last.fetch("attributes")).to include(
      "cooked" => reply.cooked,
      "liked" => true,
      "replyToPostNumber" => 1,
    )
    expect(posts.last.fetch("attributes")).not_to have_key("raw")
    get URI(posts.last.dig("links", "self")).request_uri, headers: headers
    expect(response.status).to eq(200)
    expect(document.dig("data", "id")).to eq(reply.id.to_s)
  end

  it "supports related posts, cursor pagination and linkage" do
    get path, headers: headers, params: { include: "posts" }
    expect(response.status).to eq(200)
    expect(document.dig("data", "attributes", "canReply")).to be_falsey
    links = document.dig("data", "relationships", "posts", "links")
    get URI(links.fetch("related")).request_uri, headers: headers, params: { page: { size: 1 } }
    expect(document.fetch("data").sole.fetch("id")).to eq(first_post.id.to_s)
    get URI(document.dig("links", "next")).request_uri, headers: headers
    expect(document.fetch("data").sole.fetch("id")).to eq(reply.id.to_s)
    get URI(links.fetch("self")).request_uri, headers: headers
    expect(document.fetch("data").pluck("id")).to eq([first_post.id, reply.id].map(&:to_s))
  end

  it "continues the included posts through the related collection without gaps" do
    replies = Fabricate.times(19, :post, topic:)
    get path, headers: headers, params: { include: "posts" }
    expect(document.fetch("included").size).to eq(20)
    links = document.dig("data", "relationships", "posts", "links")
    cursor = URI(links.fetch("next")).query
    get "#{URI(links.fetch("related")).path}?#{cursor}", headers: headers
    expect(document.fetch("data").sole.fetch("id")).to eq(replies.last.id.to_s)
    expect(document.dig("links", "next")).to be_nil
  end

  it "excludes hidden, deleted and whisper posts even when requested directly" do
    hidden = Fabricate(:post, topic:, hidden: true)
    deleted = Fabricate(:post, topic:, deleted_at: 1.day.ago)
    whisper = Fabricate(:post, topic:, post_type: Post.types[:whisper])
    get path, headers: headers, params: { include: "posts" }
    expect(document.fetch("included").pluck("id")).to eq([first_post.id, reply.id].map(&:to_s))
    [hidden, deleted, whisper].each do |post|
      get "/api/discussion-posts/#{post.id}", headers: headers
      expect(response.status).to eq(404)
    end
  end

  it "enforces site and category access on all routes" do
    routes = [
      path,
      "#{path}/posts",
      "#{path}/relationships/posts",
      "/api/discussion-posts/#{reply.id}",
    ]
    SiteSetting.login_required = true
    routes.each do |url|
      get url, headers: headers
      expect(response.status).to eq(403)
    end
    topic.update!(category: Fabricate(:private_category, group: Group[:staff]))
    sign_in(user)
    routes.each do |url|
      get url, headers: headers
      expect(response.status).to eq(404)
    end
  end
end
