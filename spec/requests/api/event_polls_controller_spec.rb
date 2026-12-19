# frozen_string_literal: true

RSpec.describe "JSON:API event polls", type: :request do
  fab!(:user)
  let(:client_id) { SecureRandom.hex }
  let(:headers) { { "Api-Version" => "2026-08-31", "CONTENT_TYPE" => "application/vnd.api+json" } }

  def poll(positions)
    body = {
      data: {
        type: "event-polls",
        attributes: {
          clientId: client_id,
          positions: positions,
        },
      },
    }
    post "/api/event-polls", params: body.to_json, headers: headers
  end

  def events
    expect(response.status).to eq(200), response.body.first(500)
    JSON.parse(response.body).dig("data", "attributes", "events")
  end

  it "delivers retained messages once and repairs ahead-of-server cursors" do
    id = MessageBus.publish("/latest", { topic_id: 123 })
    poll("/latest" => id - 1)
    expect(events.sole).to include(
      "messageId" => id,
      "channel" => "/latest",
      "data" => {
        "topic_id" => 123,
      },
    )
    poll("/latest" => id)
    expect(events).to be_empty
    poll("/latest" => id + 5)
    expect(events.sole).to include("channel" => "/__status", "data" => { "/latest" => id })
  end

  it "uses MessageBus user, group and client filters" do
    sign_in(user)
    group = Fabricate(:group)
    group.add(user)
    channel = "/notification/#{user.id}"
    id = MessageBus.publish(channel, "mine", user_ids: [user.id])
    MessageBus.publish(channel, "other", user_ids: [Fabricate(:user).id])
    MessageBus.publish(channel, "restricted", group_ids: [Group[:staff].id])
    MessageBus.publish(channel, "member", group_ids: [group.id])
    MessageBus.publish(channel, "wrong client", client_ids: [SecureRandom.hex])
    poll(channel => id - 1)
    expect(events.pluck("data")).to include("mine", "member")
    expect(events.pluck("data")).not_to include("other", "restricted", "wrong client")
  end

  it "permits visible discussions and rejects private or unrelated channels" do
    opening = Fabricate(:post)
    channel = "/topic/#{opening.topic_id}"
    id = MessageBus.publish(channel, "hello")
    poll(channel => id - 1)
    expect(events.sole.fetch("data")).to eq("hello")
    private_topic = Fabricate(:topic, category: Fabricate(:private_category, group: Group[:staff]))
    Fabricate(:post, topic: private_topic)
    ["/topic/#{private_topic.id}", "/notification/#{user.id}", "/admin"].each do |denied|
      poll(denied => 0)
      expect(response.status).to eq(403)
    end
  end

  it "allows polling during read-only mode and rechecks access after a topic moves" do
    topic = Fabricate(:post).topic
    channel = "/topic/#{topic.id}"
    position = MessageBus.last_id(channel)
    Discourse.enable_readonly_mode
    poll(channel => position)
    expect(events).to be_empty
    Discourse.disable_readonly_mode
    topic.update!(category: Fabricate(:private_category, group: Group[:staff]))
    poll(channel => position)
    expect(response.status).to eq(403)
  ensure
    Discourse.disable_readonly_mode
  end

  it "checks private forums, invalid cursors and key scopes" do
    poll("/latest" => "bad")
    expect(response.status).to eq(400)
    SiteSetting.login_required = true
    poll("/latest" => 0)
    expect(response.status).to eq(403)
    key = Fabricate(:readonly_user_api_key)
    headers["User-Api-Key"] = key.key
    poll("/latest" => 0)
    expect(response.status).to eq(403)
    key.scopes.create!(name: "message_bus")
    poll("/latest" => MessageBus.last_id("/latest"))
    expect(events).to be_empty
  end
end
