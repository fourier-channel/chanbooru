# frozen_string_literal: true

require "test_helper"

# LOGIN HELP on the booru (fourier-auth docs/login-help.md; coordinator #530,
# routes #542): the request form at /password_reset, the review page staff
# open from the moderator dashboard, and the admin's Approve / Deny. Moderators
# read; only admins act -- refused at approve AND at deny.
class LoginHelpControllerTest < ActionDispatch::IntegrationTest
  LINK = "https://auth.example.net/login?help#AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

  def ask(username = "walkprobe", contact: "@friend on the chat", note: "I joined in May")
    post password_reset_path, params: { login_help: { username: username, contact: contact, note: note }}
  end

  def open_request(username = "walkprobe")
    LoginHelpRequest.ask(username: username, contact: "@friend on the chat", note: "I joined in May", ip: "203.0.113.7")
  end

  setup do
    @moderator = create(:moderator_user)
    @admin = create(:admin_user)
  end

  context "the form" do
    should "be offered to a signed-out visitor, with the plain help text and no vault named" do
      get password_reset_path

      assert_response :success
      assert_select "form input[name='login_help[username]']"
      assert_select "form textarea[name='login_help[contact]']"
      assert_select "form textarea[name='login_help[note]']"
      assert_match(/We don't keep email addresses/, response.body)
      assert_match(/deleted within 7 days of the decision/, response.body)
      assert_select ".login-help-vault-line", count: 0
    end

    should "carry the vault line when one is set" do
      Danbooru.config.stubs(:fourier_login_help_vault_line).returns("A vault we like: Example Vault.")
      get password_reset_path

      assert_select ".login-help-vault-line", text: "A vault we like: Example Vault."
    end

    should "be offered to a signed-in member too" do
      get_auth password_reset_path, create(:user)

      assert_response :success
      assert_select "form input[name='login_help[username]']"
    end

    should "answer the same for any name, keep the request, and keep the contact and note out of the log" do
      ask("walkprobe")
      first = [response.status, flash[:notice]]
      ask("nobody.has.this.name", note: "x")

      assert_equal(first, [response.status, flash[:notice]])
      assert_redirected_to password_reset_path
      assert_equal(%w[nobody.has.this.name walkprobe], LoginHelpRequest.order(:username).pluck(:username))
      assert_equal("[FILTERED]", request.filtered_parameters.dig("login_help", "contact"))
      assert_equal("[FILTERED]", request.filtered_parameters.dig("login_help", "note"))
    end

    should "answer a request over a limit with the wait, keeping nothing new" do
      ask
      ask

      assert_redirected_to password_reset_path
      assert_match(/already waiting/, flash[:notice])
      assert_equal(1, LoginHelpRequest.count)
    end

    should "say what is wrong with a name no account could have" do
      ask("not a name")

      assert_response 422
      assert_match(/letters, digits/, response.body)
      assert_equal(0, LoginHelpRequest.count)
    end
  end

  context "the alert and the queue" do
    setup { open_request }

    should "show an admin the count of open requests, and nothing of them, in the navbar" do
      get_auth posts_path, @admin

      assert_select "#nav-login-help-alert", text: /Login Help\s*1/
      assert_no_match(/friend on the chat/, response.body)
    end

    # The Modulation navbar draws NavSurface, not the classic template (#813:
    # the owner saw no item there while request #1 waited).
    should "be a Login Help pill with the count in the Modulation navbar, for an admin and the owner only" do
      [@admin, create(:owner_user)].each do |user|
        get_auth posts_path(preset: "modulation"), user
        assert_select "#top.modnav a.modnav-pill[href=?]", moderator_dashboard_path(anchor: "login-help-queue"), text: /Login Help\s*1/, count: 1
      end

      get_auth posts_path(preset: "modulation"), @moderator
      assert_select "#top.modnav .modnav-pill", text: /Login Help/, count: 0
    end

    should "leave the pill out when nothing is waiting" do
      LoginHelpRequest.waiting.find_each { it.update!(status: "denied", decided_at: Time.zone.now) }

      get_auth posts_path(preset: "modulation"), @admin
      assert_select "#top.modnav .modnav-pill", text: /Login Help/, count: 0
      get_auth posts_path, @admin
      assert_select "#nav-login-help-alert", count: 0
    end

    should "show the open requests to a moderator on the dashboard" do
      get_auth moderator_dashboard_path, @moderator

      assert_select "#login-help-queue a[href=?]", edit_password_reset_path(login_help: LoginHelpRequest.last.id)
    end

    should "not show the queue to a member" do
      get_auth moderator_dashboard_path, create(:user)

      assert_select "#login-help-queue", count: 0
    end
  end

  context "the review page" do
    setup do
      @help_request = open_request
      LoginHelp.any_instance.stubs(:aids).returns({ "exists" => true, "registered_day" => "2026-12-07", "signed_in_sessions" => 1 })
    end

    should "show a moderator the aids, the contact and the note, with no way to act" do
      get_auth edit_password_reset_path(login_help: @help_request.id), @moderator

      assert_response :success
      assert_match(/2026-12-07/, response.body)
      assert_match(/friend on the chat/, response.body)
      assert_select "input[value=Approve]", count: 0
      assert_select "input[value=Deny]", count: 0
    end

    should "offer an admin Approve, with sign out everywhere unticked, and Deny" do
      get_auth edit_password_reset_path(login_help: @help_request.id), @admin

      assert_select "input[value=Approve]"
      assert_select "input[type=checkbox][name='login_help[sign_out_all]']:not([checked])"
      assert_select "input[value=Deny]"
    end

    should "say why the aids are missing when fourier-auth cannot be asked" do
      LoginHelp.any_instance.stubs(:aids).raises(LoginHelp::Failure, "fourier-auth did not answer. Fix: check fourier-auth")
      get_auth edit_password_reset_path(login_help: @help_request.id), @admin

      assert_response :success
      assert_match(/Fix: check fourier-auth/, response.body)
    end

    should "be refused to a member and a signed-out visitor" do
      get_auth edit_password_reset_path(login_help: @help_request.id), create(:user)
      assert_response 403

      get edit_password_reset_path(login_help: @help_request.id)
      assert_response 403
    end
  end

  context "deciding" do
    setup { @help_request = open_request }

    should "refuse a moderator at approve, asking fourier-auth for nothing" do
      LoginHelp.any_instance.expects(:issue).never
      put_auth password_reset_path, @moderator, params: { login_help: { id: @help_request.id, decision: "approve" }}

      assert_response 403
      assert_equal("open", @help_request.reload.status)
    end

    should "refuse a moderator at deny" do
      put_auth password_reset_path, @moderator, params: { login_help: { id: @help_request.id, decision: "deny" }}

      assert_response 403
      assert_equal("open", @help_request.reload.status)
    end

    should "let an admin deny, recording who and when" do
      put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "deny" }}

      assert_equal(["denied", @admin.id], [@help_request.reload.status, @help_request.decider_id])
      assert_not_nil(@help_request.decided_at)
    end

    should "let an admin approve: the link shown once, stored nowhere, logged nowhere" do
      LoginHelp.any_instance.expects(:issue).with("walkprobe", request_id: @help_request.id, sign_out_all: false)
               .returns(LoginHelp::Issued.new(link: LINK, expires_at: 1.day.from_now, owner_notice: "queued"))
      log = StringIO.new
      logger = ActiveSupport::Logger.new(log)
      Rails.logger.broadcast_to(logger)
      begin
        put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "approve" }}
      ensure
        Rails.logger.stop_broadcasting_to(logger)
      end

      assert_response :success
      assert_includes(response.body, LINK)
      assert_equal("no-store", response.headers["Cache-Control"])
      assert_equal(["approved", @admin.id, false], [@help_request.reload.status, @help_request.decider_id, @help_request.sign_out_all])
      assert_not_includes(LoginHelpRequest.connection.select_all("SELECT * FROM login_help_requests").to_a.to_s, "AAAAAAAAAA")
      assert_not_includes(log.string, "AAAAAAAAAA")
    end

    should "sign out everywhere only when the admin ticked it" do
      LoginHelp.any_instance.expects(:issue).with("walkprobe", request_id: @help_request.id, sign_out_all: true)
               .returns(LoginHelp::Issued.new(link: LINK, expires_at: 1.day.from_now, owner_notice: "queued"))
      put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "approve", sign_out_all: "1" }}

      assert(@help_request.reload.sign_out_all)
    end

    should "leave the request open and show fourier-auth's fix when it refuses" do
      LoginHelp.any_instance.stubs(:issue).raises(LoginHelp::Failure, "no account by that name. Fix: check the spelling with the user; nothing was issued")
      LoginHelp.any_instance.stubs(:aids).returns({ "exists" => false })
      put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "approve" }}

      assert_equal("open", @help_request.reload.status)
      assert_match(/Fix: check the spelling/, response.body)
    end

    context "for an account at or above the approver's level" do
      setup { @matrix_id = "@walkprobe:#{Danbooru.config.fourier_matrix_server_name}" }

      should "refuse an admin approving for another admin's account, asking fourier-auth for nothing" do
        create(:admin_user, matrix_id: @matrix_id)
        LoginHelp.any_instance.expects(:issue).never
        put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "approve" }}

        assert_response 403
        assert_match(/site owner/, response.body)
        assert_equal("open", @help_request.reload.status)
      end

      should "refuse an admin approving for the Owner's account" do
        create(:owner_user, matrix_id: @matrix_id)
        LoginHelp.any_instance.expects(:issue).never
        put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "approve" }}

        assert_response 403
        assert_equal("open", @help_request.reload.status)
      end

      should "let an admin approve for a moderator's account, below an admin" do
        create(:moderator_user, matrix_id: @matrix_id)
        LoginHelp.any_instance.expects(:issue).returns(LoginHelp::Issued.new(link: LINK, expires_at: 1.day.from_now, owner_notice: "queued"))
        put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "approve" }}

        assert_response :success
        assert_equal("approved", @help_request.reload.status)
      end

      should "let the Owner approve for an admin's account" do
        create(:admin_user, matrix_id: @matrix_id)
        LoginHelp.any_instance.expects(:issue).returns(LoginHelp::Issued.new(link: LINK, expires_at: 1.day.from_now, owner_notice: "queued"))
        put_auth password_reset_path, create(:owner_user), params: { login_help: { id: @help_request.id, decision: "approve" }}

        assert_response :success
        assert_equal("approved", @help_request.reload.status)
      end

      should "let the Owner approve for an account at the Owner's own level" do
        owner = create(:owner_user, matrix_id: @matrix_id)
        LoginHelp.any_instance.expects(:issue).returns(LoginHelp::Issued.new(link: LINK, expires_at: 1.day.from_now, owner_notice: "queued"))
        put_auth password_reset_path, owner, params: { login_help: { id: @help_request.id, decision: "approve" }}

        assert_response :success
        assert_equal("approved", @help_request.reload.status)
      end

      should "still let an admin deny it" do
        create(:admin_user, matrix_id: @matrix_id)
        put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "deny" }}

        assert_equal("denied", @help_request.reload.status)
      end

      should "tell the admin on the review page that the Owner approves it" do
        create(:admin_user, matrix_id: @matrix_id)
        get_auth edit_password_reset_path(login_help: @help_request.id), @admin

        assert_response :success
        assert_select "input[name='login_help[decision]'][value='approve']", count: 0
        assert_select "input[name='login_help[decision]'][value='deny']"
        assert_match(/site owner/, response.body)
      end
    end

    should "tell the admin whether fourier-auth told the account's owner" do
      { "queued" => /owner of the account was told by direct message/,
        "not queued: the notice could not be written: EACCES" => /NOT told.*the notice could not be written: EACCES.*Tell them yourself/m,
        nil => /did not say whether the owner of the account was told/ }.each do |notice, said|
        request = open_request("walkprobe#{notice.to_s.length}")
        LoginHelp.any_instance.expects(:issue).returns(LoginHelp::Issued.new(link: LINK, expires_at: 1.day.from_now, owner_notice: notice))
        put_auth password_reset_path, @admin, params: { login_help: { id: request.id, decision: "approve" }}

        assert_match(said, response.body, "owner_notice #{notice.inspect}")
      end
    end

    should "not decide a request twice" do
      @help_request.update!(status: "denied", decider: @admin, decided_at: Time.zone.now)
      LoginHelp.any_instance.expects(:issue).never
      put_auth password_reset_path, @admin, params: { login_help: { id: @help_request.id, decision: "approve" }}

      assert_response 409
      assert_equal("denied", @help_request.reload.status)
    end
  end
end
