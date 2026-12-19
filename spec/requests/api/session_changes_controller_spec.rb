# frozen_string_literal: true

require "rotp"

RSpec.describe "JSON:API browser sessions", type: :request do
  fab!(:user)
  let(:headers) { { "Api-Version" => "2026-08-31", "CONTENT_TYPE" => "application/vnd.api+json" } }
  let(:path) { "/api/sessions/current" }

  def login(**changes)
    credentials = { login: user.username, password: "myawesomepassword" }.merge(changes)
    post "/api/sessions",
         params: { data: { type: "sessions", attributes: credentials } }.to_json,
         headers: headers
  end

  def viewer
    get path, headers: headers
    JSON.parse(response.body).dig("data", "attributes", "currentUser")
  end

  before { EmailToken.confirm(Fabricate(:email_token, user: user).token) }

  it "uses a real session with CSRF protection for both login and logout" do
    ActionController::Base.allow_forgery_protection = true
    login
    expect(response.status).to eq(403)
    expect(viewer).to be_nil
    headers["X-CSRF-Token"] = JSON.parse(response.body).dig("data", "attributes", "csrfToken")
    login
    expect(response.status).to eq(204), response.body.first(400)
    expect(viewer.fetch("id")).to eq(user.id)
    headers.delete("X-CSRF-Token")
    delete path, headers: headers
    expect(response.status).to eq(403)
    expect(viewer.fetch("id")).to eq(user.id)
    headers["X-CSRF-Token"] = JSON.parse(response.body).dig("data", "attributes", "csrfToken")
    delete path, headers: headers
    expect(response.status).to eq(204)
    expect(viewer).to be_nil
  ensure
    ActionController::Base.allow_forgery_protection = false
  end

  it "does not log in on invalid credentials or malformed attributes" do
    login(password: "wrong")
    expect(response.status).to eq(403)
    expect(JSON.parse(response.body).fetch("errors").first.fetch("detail")).to be_present
    login(password: ["myawesomepassword"])
    expect(response.status).to eq(400)
    login(admin: true)
    expect(response.status).to eq(400)
    expect(viewer).to be_nil
  end

  it "requires the account's second factor" do
    factor = Fabricate(:user_second_factor_totp, user: user)
    login
    expect(response.status).to eq(403)
    expect(JSON.parse(response.body).fetch("errors").first.fetch("meta")).to include(
      "secondFactorRequired" => true,
      "totpEnabled" => true,
    )
    expect(viewer).to be_nil
    login(secondFactorMethod: 1, secondFactorToken: ROTP::TOTP.new(factor.data).now)
    expect(response.status).to eq(204)
    expect(viewer.fetch("id")).to eq(user.id)
  end

  it "accepts a backup code once and leaves the authenticator enabled" do
    Fabricate(:user_second_factor_totp, user: user)
    Fabricate(:user_second_factor_backup, user: user)
    login(secondFactorMethod: 2, secondFactorToken: "iAmValidBackupCode")
    expect(response.status).to eq(204)
    expect(viewer.fetch("id")).to eq(user.id)
    delete path, headers: headers
    login(secondFactorMethod: 2, secondFactorToken: "iAmValidBackupCode")
    expect(response.status).to eq(403)
    expect(viewer).to be_nil
  end

  it "shares rate limits with password login through the existing session route" do
    RateLimiter.enable
    SiteSetting.max_logins_per_ip_per_hour = 2
    post "/session.json", params: { login: user.username, password: "wrong" }
    login(password: "wrong")
    expect(response.status).to eq(403)
    login
    expect(response.status).to eq(429)
    expect(response.headers["Retry-After"].to_i).to be_positive
    expect(viewer).to be_nil
  end

  it "supports login on private forums and rejects an inactive account" do
    SiteSetting.login_required = true
    user.update!(active: false)
    login
    expect(response.status).to eq(403)
    expect(response.body).not_to include(user.email)
    expect(viewer).to be_nil
    user.update!(active: true)
    login
    expect(response.status).to eq(204)
    expect(viewer.fetch("id")).to eq(user.id)
  end

  it "rejects unversioned requests, API credentials and disabled password login" do
    headers.delete("Api-Version")
    login
    expect(response.status).to eq(400)
    headers["Api-Version"] = "2026-08-31"
    headers["User-Api-Key"] = Fabricate(
      :user_api_key,
      scopes: [Fabricate.build(:user_api_key_scope, name: "write")],
    ).key
    login
    expect(response.status).to eq(403)
    headers.delete("User-Api-Key")
    SiteSetting.enable_local_logins = false
    login
    expect(response.status).to eq(403)
    expect(viewer).to be_nil
  end
end
