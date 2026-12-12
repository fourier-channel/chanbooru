require "test_helper"

class SessionLoaderTest < ActiveSupport::TestCase
  context "SessionLoader" do
    setup do
      @request = mock
      @request.stubs(:host).returns("danbooru")
      @request.stubs(:remote_ip).returns("127.0.0.1")
      @request.stubs(:path).returns("/")
      @request.stubs(:authorization).returns(nil)
      @request.stubs(:cookie_jar).returns({})
      @request.stubs(:cookies).returns({})
      @request.stubs(:parameters).returns({})
      @request.stubs(:query_parameters).returns({})
      @request.stubs(:session).returns({})
      @request.stubs(:headers).returns({})
      @request.stubs(:get_header).returns(nil) # no Matrix identity
      SessionLoader.any_instance.stubs(:initialize_session_cookies)
    end

    teardown do
      CurrentUser.user = nil
      CurrentUser.safe_mode = nil
    end

    context ".load" do
      should "not log in a session without a login session" do
        @user = create(:user)
        @request.stubs(:session).returns({ user_id: @user.id })
        UserEvent.expects(:create_from_request!).never
        User.any_instance.expects(:with_lock).never
        # Fork: the cookie's whole session is emptied, as logout empties it.
        @request.expects(:reset_session).once
        SessionLoader.new(@request).load

        assert_equal(true, CurrentUser.user.is_anonymous?)
      end

      context "for a login session" do
        setup do
          freeze_time
          @user = create(:user)
        end

        should "update when the session was last seen" do
          login_session = create(:login_session, user: @user, last_seen_at: 2.hours.ago)
          @request.stubs(:session).returns({ user_id: @user.id, login_id: login_session.login_id })
          SessionLoader.new(@request).load

          assert_equal(@user, CurrentUser.user)
          assert_equal(Time.zone.now, login_session.reload.last_seen_at)
        end

        should "not update when the session was last seen less than an hour ago" do
          login_session = create(:login_session, user: @user, last_seen_at: 30.minutes.ago)
          @request.stubs(:session).returns({ user_id: @user.id, login_id: login_session.login_id })
          SessionLoader.new(@request).load

          assert_equal(@user, CurrentUser.user)
          assert_equal(30.minutes.ago, login_session.reload.last_seen_at)
        end
      end
    end

    context ".safe_mode?" do
      should "return true if the hostname is safebooru.donmai.us" do
        @request.stubs(:host).returns("safebooru.donmai.us")
        SessionLoader.new(@request).load

        assert_equal(true, CurrentUser.safe_mode?)
      end

      should "return false if the host contains the string danbooru" do
        @request.stubs(:host).returns("danbooru")
        SessionLoader.new(@request).load

        assert_equal(false, CurrentUser.safe_mode?)
      end

      should "return true if the user has enabled the safe mode account setting" do
        @user = create(:user, enable_safe_mode: true)
        @login_session = create(:login_session, user: @user)
        @request.stubs(:session).returns(user_id: @user.id, login_id: @login_session.login_id)
        SessionLoader.new(@request).load

        assert_equal(true, CurrentUser.safe_mode?)
      end

      # Developer, 2026-12-06 (board q-new-account-safe-mode, B): a Restricted
      # account always browses in safe mode, with no opt-out. Leaving
      # Restricted is the switch that will sit behind age verification.
      context "for a Restricted account" do
        setup do
          @user = create(:restricted_user, enable_safe_mode: false)
          login_session = create(:login_session, user: @user)
          @request.stubs(:session).returns(user_id: @user.id, login_id: login_session.login_id)
        end

        should "be on, whatever its own setting says" do
          SessionLoader.new(@request).load

          assert_equal(true, CurrentUser.safe_mode?, "fix: SessionLoader#set_safe_mode turns safe mode on for a Restricted account")
        end

        should "be off once the account is a Member" do
          @user.update!(level: User::Levels::MEMBER)
          SessionLoader.new(@request).load

          assert_equal(false, CurrentUser.safe_mode?)
        end
      end

      # Developer, 2026-12-12 (q-member-start-safe-mode, b): a new account starts
      # at Member with safe mode locked on until it is age-checked. The lock
      # holds at every rank (q-locked-staff, default until answered).
      context "for an account not yet age-checked" do
        setup do
          @user = create(:user, enable_safe_mode: false, age_check_pending: true)
          login_session = create(:login_session, user: @user)
          @request.stubs(:session).returns(user_id: @user.id, login_id: login_session.login_id)
        end

        should "be on for a Member, whatever its own setting says" do
          SessionLoader.new(@request).load

          assert_equal(true, CurrentUser.safe_mode?, "fix: SessionLoader#set_safe_mode turns safe mode on while User#safe_mode_locked?")
        end

        should "be on at every rank" do
          @user.update!(level: User::Levels::ADMIN)
          SessionLoader.new(@request).load

          assert_equal(true, CurrentUser.safe_mode?)
        end

        should "be off once the account is age-checked" do
          @user.update!(age_check_pending: false)
          SessionLoader.new(@request).load

          assert_equal(false, CurrentUser.safe_mode?)
        end
      end

      should "leave an existing Member as it was" do
        assert_equal(false, create(:user).age_check_pending, "fix: the users.age_check_pending column defaults to false, so existing rows are unchanged")
      end

      context "for a viewer signed out, with the default-deny rule in force" do
        setup do
          Danbooru.config.stubs(:anonymous_default_deny?).returns(true)
          @request.stubs(:get_header).returns(nil)
          @request.stubs(:remote_addr).returns("10.0.0.5")
          MediaDoorAsk.instance_variable_set(:@door_addresses, nil) # its lookup is kept between requests
        end

        should "be on: signed-out viewers see rating g only" do
          SessionLoader.new(@request).load

          assert_equal(true, CurrentUser.safe_mode?)
        end

        should "be off for a signed-in member" do
          @user = create(:user)
          login_session = create(:login_session, user: @user)
          @request.stubs(:session).returns(user_id: @user.id, login_id: login_session.login_id)
          SessionLoader.new(@request).load

          assert_equal(false, CurrentUser.safe_mode?)
        end

        # An identity left without a booru account has not left Restricted.
        should "be on for a verified Matrix identity with no booru account" do
          @request.stubs(:get_header).with(FourierIdentity::HEADER).returns("@bob:41chan.net")
          @request.stubs(:get_header).with("fourier_identity.from_proxy").returns(true)
          @request.stubs(:has_header?).returns(true)
          SessionLoader.new(@request).load

          assert_equal(true, CurrentUser.user.is_anonymous?, "fixture: no account is made for this request")
          assert_equal(true, CurrentUser.safe_mode?, "fix: SessionLoader#accountless_safe_mode? holds for a verified identity with no account")
        end

        should "stay on for the retired token-holder ask, even from the media door" do
          Danbooru.config.stubs(:fourier_media_door).returns("fourier-auth")
          Resolv.stubs(:getaddresses).with("fourier-auth").returns(["10.0.0.5"])
          @request.stubs(:query_parameters).returns({ "media_door" => "token_holder" })
          SessionLoader.new(@request).load

          assert_equal(true, CurrentUser.safe_mode?)
        end
      end

      # The default-deny rule changes nothing for a Matrix-signed viewer.
      should "be on for a verified Matrix identity with no booru account, with the default-deny rule off" do
        Danbooru.config.stubs(:anonymous_default_deny?).returns(false)
        @request.stubs(:get_header).returns(nil)
        @request.stubs(:get_header).with(FourierIdentity::HEADER).returns("@bob:41chan.net")
        @request.stubs(:get_header).with("fourier_identity.from_proxy").returns(true)
        @request.stubs(:has_header?).returns(true)
        SessionLoader.new(@request).load

        assert_equal(true, CurrentUser.user.is_anonymous?, "fixture: no account is made for this request")
        assert_equal(true, CurrentUser.safe_mode?, "fix: SessionLoader#accountless_safe_mode? holds for an identity whether or not default-deny is on")
      end

      should "not raise if the request has no remote ip" do
        @request.stubs(:remote_ip).returns(nil)

        assert_nothing_raised do
          SessionLoader.new(@request).load
        end
      end
    end
  end
end
