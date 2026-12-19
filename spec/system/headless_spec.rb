# frozen_string_literal: true

RSpec.describe "Standalone forum client" do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:post)
  let(:forum) { PageObjects::Pages::Headless.new }

  before { global_setting :headless, true }

  it "signs in on a private site with an authenticator and logs out" do
    SiteSetting.login_required = true
    user.update!(password: "supersecurepassword")
    EmailToken.confirm(Fabricate(:email_token, user: user).token)
    factor = Fabricate(:user_second_factor_totp, user: user)
    forum.visit_path("/login")
    forum.login(user.username, "supersecurepassword")
    forum.confirm_factor(factor.totp_object.now)
    expect(forum).to have_member(user.username)
    forum.submit(:logout)
    expect(forum).to have_login
  end

  context "with verified credentials" do
    before do
      user.update!(password: "supersecurepassword")
      EmailToken.confirm(Fabricate(:email_token, user: user).token)
    end

    it "accepts a backup code once" do
      factor = Fabricate(:user_second_factor_backup, user: user)
      forum.visit_path("/login")
      forum.login(user.username, "supersecurepassword")
      forum.confirm_factor("iAmValidBackupCode")
      expect(forum).to have_member(user.username)
      expect(factor.reload.enabled).to eq(false)
    end

    it "authenticates a hardware second factor" do
      with_security_key(user) do
        forum.visit_path("/login")
        forum.login(user.username, "supersecurepassword")
        forum.use_key
        expect(forum).to have_member(user.username)
      end
    end

    it "logs in with a resident passkey" do
      SiteSetting.enable_passkeys = true
      with_security_key(user, passkey: true) do
        forum.visit_path("/login")
        forum.submit(:passkey)
        expect(forum).to have_member(user.username)
      end
    end
  end

  context "with an external provider" do
    include OmniauthHelpers

    before do
      OmniAuth.config.test_mode = true
      enable_auth_provider(:google_oauth2)
    end

    after { reset_omniauth_config(:google_oauth2) }

    it "completes provider registration" do
      mock_google_auth
      forum.visit_path("/login")
      forum.start_provider
      forum.finish_provider_signup
      expect(forum).to have_member("newprovider")
    end

    it "completes a provider challenge before logging in" do
      SiteSetting.enforce_second_factor_on_external_auth = true
      factor = Fabricate(:user_second_factor_totp, user: user)
      mock_google_auth(email: user.email)
      forum.visit_path("/login")
      forum.start_provider
      forum.confirm_factor(factor.totp_object.now, :verify)
      expect(forum).to have_member(user.username)
    end
  end

  it "logs in using the emailed one-time code" do
    SiteSetting.enable_local_logins_via_email = true
    SiteSetting.enable_local_logins_via_code = true
    Jobs.run_immediately!
    EmailToken.confirm(Fabricate(:email_token, user: user).token)
    forum.visit_path("/login")
    forum.request_login_code(user.email)
    expect(forum).to have_message(:sent)
    mail = ActionMailer::Base.deliveries.last
    expect(mail.to).to contain_exactly(user.email)
    forum.enter_code(mail.subject[/(\d{6})/, 1])
    forum.submit(:verify)
    expect(forum).to have_member(user.username)
  end

  it "redeems an email login link after confirmation" do
    SiteSetting.enable_local_logins_via_email = true
    token = Fabricate(:email_token, user: user, scope: EmailToken.scopes[:email_login])
    forum.visit_path("/session/email-login/#{token.token}")
    forum.submit(:login)
    expect(forum).to have_member(user.username)
  end

  it "changes the password with a recovery token" do
    token = Fabricate(:email_token, user: user, scope: EmailToken.scopes[:password_reset])
    forum.visit_path("/u/password-reset/#{token.token}")
    forum.change_password("a-replacement-password123")
    expect(forum).to have_member(user.username)
    expect(user.reload.confirm_password?("a-replacement-password123")).to eq(true)
  end

  it "registers and activates a new account" do
    forum.visit_path("/signup")
    forum.register
    expect(forum).to have_message(:sent)
    account = User.find_by!(username: "newreader")
    token = Fabricate(:email_token, user: account)
    forum.visit_path("/u/activate-account/#{token.token}")
    forum.submit(:activate)
    expect(forum).to have_member(account.username)
  end

  context "with a device requesting access" do
    before { SiteSetting.user_api_key_allowed_groups = Group::AUTO_GROUPS[:trust_level_0] }
    after { clear_user_api_key_device_auth_redis! }

    let(:device) do
      create_user_api_key_device_auth_request!(
        params: {
          scopes: "read,write",
          client_id: SecureRandom.hex,
          application_name: "Reader",
          public_key: OpenSSL::PKey::RSA.new(2048).public_key.to_pem,
          nonce: SecureRandom.hex,
          padding: "oaep",
          expires_in_seconds: 1.day.to_i,
        },
      )
    end

    it "resumes a device request after login and checks the code" do
      user.update!(password: "supersecurepassword")
      EmailToken.confirm(Fabricate(:email_token, user: user).token)
      forum.visit_path("/user-api-key/activate?request=#{device[:request_token]}")
      forum.login(user.username, "supersecurepassword")
      expect(forum).to have_message(:write)
      forum.enter_code(device[:user_code])
      forum.submit(:approve)
      expect(forum).to have_message(:approved)
    end

    it "returns an encrypted key only after approval" do
      sign_in(user)
      rsa = OpenSSL::PKey::RSA.new(2048)
      params = {
        scopes: "read",
        client_id: SecureRandom.hex,
        application_name: "Reader",
        public_key: rsa.public_key.to_pem,
        nonce: SecureRandom.hex,
        padding: "oaep",
      }
      forum.visit_path("/user-api-key/new?#{params.to_query}")
      forum.submit(:approve)
      encrypted = Base64.decode64(forum.encrypted_payload)
      payload = JSON.parse(rsa.private_decrypt(encrypted, OpenSSL::PKey::RSA::PKCS1_OAEP_PADDING))
      expect(payload.fetch("nonce")).to eq(params.fetch(:nonce))
      expect(UserApiKey.with_key(payload.fetch("key")).first.user_id).to eq(user.id)
    end

    it "can deny a manually entered request" do
      sign_in(user)
      forum.visit_path("/user-api-key/activate")
      forum.enter_code(device[:user_code])
      forum.submit(:verify)
      expect(forum).to have_message(:write)
      forum.submit(:deny)
      expect(forum).to have_message(:denied)
    end
  end

  it "opens a discussion from the latest list and reads back a new reply" do
    sign_in(user)
    forum.open_topic(post.topic)
    reply = "Writing a reply from the standalone client."
    forum.reply(reply)
    expect(forum).to have_post(reply)
  end

  it "shows when a reply needs moderator approval" do
    SiteSetting.approve_post_count = 1
    sign_in(user)
    forum.open_topic(post.topic)
    forum.reply("A first reply that needs moderator approval.")
    expect(forum).to have_pending_reply
  end
end
