# frozen_string_literal: true

RSpec.describe "JSON:API discussion writes", type: :request do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category:) }
  fab!(:opening) { Fabricate(:post, topic:) }

  let(:headers) { { "Api-Version" => "2026-08-31", "CONTENT_TYPE" => "application/vnd.api+json" } }
  let(:raw) { "Which of the northern approaches is best after the first snowfall?" }
  let(:discussion) do
    { title: "Choosing a winter route through the pass", categoryId: category.id, raw: raw }
  end
  let(:reply) { { topicId: topic.id, raw: raw, replyToPostNumber: opening.post_number } }
  let(:like_path) { "/api/discussion-posts/#{opening.id}/like" }

  def submit(type, attributes)
    body = { data: { type: type, attributes: attributes } }
    post "/api/#{type}", params: body.to_json, headers: headers
  end

  def document
    JSON.parse(response.body)
  end

  it "requires authentication for every write" do
    submit("discussions", discussion)
    expect(response.status).to eq(403)
    submit("discussion-posts", reply)
    expect(response.status).to eq(403)
    post like_path, headers: headers
    expect(response.status).to eq(403)
    delete like_path, headers: headers
    expect(response.status).to eq(403)
  end

  context "when signed in" do
    before { sign_in(user) }

    it "creates a discussion with an opening post and a canonical link" do
      submit("discussions", discussion)
      expect(response.status).to eq(201), response.body.first(500)
      created = Topic.find(document.dig("data", "id"))
      expect(created.category).to eq(category)
      expect(created.first_post).to have_attributes(raw: raw, user: user)
      expect(document.dig("data", "attributes", "title")).to eq(created.title)
      expect(response.headers["Location"]).to end_with("/api/discussions/#{created.id}")
    end

    it "creates a reply to the specified post without exposing raw markdown" do
      submit("discussion-posts", reply)
      expect(response.status).to eq(201), response.body.first(500)
      created = Post.find(document.dig("data", "id"))
      expect(created).to have_attributes(
        topic: topic,
        raw: raw,
        user: user,
        reply_to_post_number: opening.post_number,
      )
      expect(document.dig("data", "attributes")).not_to have_key("raw")
    end

    it "queues replies that require review without publishing them" do
      SiteSetting.approve_unless_allowed_groups = Group::AUTO_GROUPS[:trust_level_4]
      expect { submit("discussion-posts", reply) }.to change(ReviewableQueuedPost, :count).by(1)
      expect(response.status).to eq(202)
      expect(document.dig("meta", "action")).to eq("enqueued")
      expect(topic.posts.where(user: user)).to be_empty
    end

    it "queues topics without returning an unpublished resource" do
      SiteSetting.approve_unless_allowed_groups = Group::AUTO_GROUPS[:trust_level_4]
      expect { submit("discussions", discussion) }.not_to change(Topic, :count)
      expect(response.status).to eq(202)
      expect(document).to eq("meta" => { "action" => "enqueued" })
    end

    it "rejects a session write without its CSRF token" do
      ActionController::Base.allow_forgery_protection = true
      expect { submit("discussion-posts", reply) }.not_to change(Post, :count)
      expect(response.status).to eq(403)
      expect(document.fetch("errors").first.dig("source", "header")).to eq("X-CSRF-Token")
    ensure
      ActionController::Base.allow_forgery_protection = false
    end

    it "checks the media type and resource type before posting" do
      body = { data: { type: "discussions", attributes: reply } }.to_json
      post "/api/discussion-posts",
           params: body,
           headers: headers.merge("CONTENT_TYPE" => "application/json")
      expect(response.status).to eq(415)
      post "/api/discussion-posts", params: body, headers: headers
      expect(response.status).to eq(409)
    end

    it "honors measured first-post typing time for a new member" do
      member = Fabricate(:trust_level_0)
      sign_in(member)
      submit("discussion-posts", { topicId: topic.id, raw: raw, typingDurationMsecs: 60_000 })
      expect(response.status).to eq(201), response.body.first(500)
      expect(member.reload).not_to be_silenced
    end

    it "reports content validation errors" do
      submit("discussion-posts", reply.merge(raw: ""))
      expect(response.status).to eq(422)
      expect(document.fetch("errors").first.fetch("detail")).to be_present
    end

    it "rejects privileged attributes and malformed IDs before publishing" do
      expect do
        submit("discussions", discussion.merge(skipValidations: true, userId: opening.user_id))
        expect(response.status).to eq(400)
        submit("discussion-posts", reply.merge(typingDurationMsecs: -1))
        expect(response.status).to eq(400)
        submit("discussion-posts", reply.merge(topicId: [topic.id]))
        expect(response.status).to eq(400)
      end.not_to change(Post, :count)
    end

    it "checks the category and topic for every action" do
      restricted = Fabricate(:private_category, group: Group[:staff])
      topic.update!(category: restricted)
      submit("discussions", discussion.merge(categoryId: restricted.id))
      expect(response.status).to eq(404)
      submit("discussion-posts", reply)
      expect(response.status).to eq(404)
      post like_path, headers: headers
      expect(response.status).to eq(404)
      delete like_path, headers: headers
      expect(response.status).to eq(404)
    end

    it "rejects hidden reply targets and closed discussions" do
      hidden = Fabricate(:post, topic:, hidden: true)
      submit("discussion-posts", reply.merge(replyToPostNumber: hidden.post_number))
      expect(response.status).to eq(404)
      topic.update!(closed: true)
      submit("discussion-posts", reply)
      expect(response.status).to eq(403)
    end

    it "likes and unlikes a post as the current user" do
      post like_path, headers: headers
      expect(response.status).to eq(204), response.body.first(500)
      expect(opening.reload.like_count).to eq(1)
      post like_path, headers: headers
      expect(response.status).to eq(403)
      delete like_path, headers: headers
      expect(response.status).to eq(204)
      expect(opening.reload.like_count).to eq(0)
      delete like_path, headers: headers
      expect(response.status).to eq(404)
    end

    it "cannot remove someone else's like or like one's own post" do
      Fabricate(:post_action, post: opening)
      delete like_path, headers: headers
      expect(response.status).to eq(404)
      own = Fabricate(:post, topic:, user:)
      post "/api/discussion-posts/#{own.id}/like", headers: headers
      expect(response.status).to eq(403)
    end
  end
end
