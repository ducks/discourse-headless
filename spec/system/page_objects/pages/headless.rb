# frozen_string_literal: true

module PageObjects
  module Pages
    class Headless < PageObjects::Pages::Base
      def visit_path(path)
        page.visit(path)
      end

      def submit(key)
        click_button(I18n.t("headless.#{key}"))
      end

      def login(username, password)
        fill_in("login", with: username)
        fill_in("password", with: password)
        submit(:login)
      end

      def start_provider
        click_button("google_oauth2")
      end

      def finish_provider_signup
        within("main") do
          fill_in("username", with: "newprovider")
          submit(:signup)
        end
      end

      def use_key
        find("select[name=second_factor_method]")
        submit(:login)
      end

      def confirm_factor(token, button = :login)
        fill_in("second_factor_token", with: token)
        submit(button)
      end

      def request_login_code(email)
        submit(:email_code)
        fill_in("email", with: email)
        submit(:email_code)
      end

      def encrypted_payload
        find("main code").text
      end

      def enter_code(code)
        fill_in("code", with: code)
      end

      def change_password(password)
        within("main") { fill_in("password", with: password) }
        submit(:reset)
      end

      def register
        within("main") do
          fill_in("username", with: "newreader")
          fill_in("email", with: "newreader@example.com")
          fill_in("password", with: "a-unique-password123")
          submit(:signup)
        end
      end

      def has_message?(key)
        has_css?("main", text: I18n.t("headless.#{key}"))
      end

      def has_member?(username)
        has_css?("#logout", text: username)
      end

      def has_login?
        has_css?("#login")
      end

      def open_topic(topic)
        page.visit("/latest")
        click_link(topic.title)
      end

      def reply(text)
        fill_in("raw", with: text)
        click_button(I18n.t("headless.reply"))
      end

      def has_pending_reply?
        has_css?("[role=status]", text: I18n.t("headless.queued"))
      end

      def has_post?(text)
        has_css?("article", text: text)
      end
    end
  end
end
