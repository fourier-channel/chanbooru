# frozen_string_literal: true

require "test_helper"

# The door SessionLoader keeps with MatrixStanding: a stored locked,
# deactivated or gone refuses however old it is; good, never-known or no
# answer yet lets in; a fresh ask is enqueued, never made inline.
class MatrixStandingDoorTest < ActionDispatch::IntegrationTest
  REFUSING = %w[locked deactivated gone].freeze

  def answer(standing)
    LoginHelp::Standing.new(standing: standing, confirmed_at: Time.zone.now, source: "mas")
  end

  setup do
    @user = create(:user, matrix_id: "@doorprobe:41chan.net")
    @key = create(:api_key, user: @user)
  end

  def get_by_key(key = @key)
    get profile_path(login: @user.name, api_key: key.key), as: :json
  end

  context "a stored refusing state" do
    should "sign out a cookie login and refuse the API key with its line, however old the answer" do
      LoginHelp.any_instance.expects(:standing).never

      REFUSING.product([1.minute, 1.year]).each do |state, age|
        @user.update_columns(matrix_standing: state, matrix_standing_confirmed_at: age.ago, matrix_standing_asked_at: age.ago) # rubocop:disable Rails/SkipsModelValidations
        login_as(@user)
        login = @user.login_sessions.active.last
        get profile_path

        assert_redirected_to(login_path(url: profile_path), "#{state} #{age.inspect}")
        assert_nil(session[:user_id])
        assert(login.reload.revoked?)

        uses = @key.reload.uses
        get_by_key

        assert_response(403, "#{state} #{age.inspect}")
        assert_includes(response.parsed_body["message"], MatrixStanding.refusal(@user.reload))
        assert_equal(uses, @key.reload.uses)
        assert(ApiKey.exists?(@key.id))
      end
    end

    should "refuse an admin the same way" do
      admin = create(:admin_user, matrix_id: "@adminprobe:41chan.net", matrix_standing: "locked")
      key = create(:api_key, user: admin)
      get profile_path(login: admin.name, api_key: key.key), as: :json

      assert_response(403)
    end
  end

  context "a letting-in state" do
    should "let a cookie login and an API key in, and ask again only once the answer is 5 minutes old" do
      [nil, "good", "never-known"].each do |state|
        @user.update_columns(matrix_standing: state, matrix_standing_asked_at: 1.minute.ago) # rubocop:disable Rails/SkipsModelValidations

        assert_no_enqueued_jobs(only: MatrixStandingJob) do
          get_by_key
          assert_response(200, state.inspect)
          login_as(@user)
          get profile_path
          assert_response(200, state.inspect)
        end
        delete session_path
      end

      @user.update_columns(matrix_standing_asked_at: 6.minutes.ago) # rubocop:disable Rails/SkipsModelValidations
      assert_enqueued_with(job: MatrixStandingJob, args: [@user.id]) { get_by_key }
    end

    should "never ask fourier-auth inside the request" do
      LoginHelp.any_instance.expects(:standing).never
      @user.update_columns(matrix_standing: nil, matrix_standing_asked_at: nil) # rubocop:disable Rails/SkipsModelValidations

      get_by_key
      assert_response(200)
    end

    should "not touch an account linked to another homeserver" do
      foreign = create(:user, matrix_id: "@doorprobe:example.org", matrix_standing: "locked")
      key = create(:api_key, user: foreign)

      assert_no_enqueued_jobs(only: MatrixStandingJob) { get profile_path(login: foreign.name, api_key: key.key), as: :json }
      assert_response(200)
    end
  end

  # A lock MAS has just lifted: fourier-auth lets the member in at once, while
  # the stored answer can still say locked for up to ASK_EVERY. The verified
  # identity on the request is the newer answer, so the cookie login stays.
  context "a stored lock, and fourier-auth vouching for the account on the same request" do
    setup do
      @user.update_columns(matrix_standing: "locked", matrix_standing_asked_at: 6.minutes.ago) # rubocop:disable Rails/SkipsModelValidations
      login_as(@user)
      @login = @user.login_sessions.active.last
    end

    should "keep the cookie login signed in on the same login session, make none, and ask as usual" do
      assert_no_difference(-> { @user.login_sessions.count }) do
        assert_enqueued_with(job: MatrixStandingJob, args: [@user.id]) do
          get profile_path, headers: { "X-Fourier-Identity" => @user.matrix_id }
        end
      end

      assert_response(200)
      assert_equal(@user.id, session[:user_id])
      assert_equal(@login.login_id, session[:login_id])
      assert_not(@login.reload.revoked?)
    end

    should "refuse the cookie login without the identity" do
      get profile_path

      assert_redirected_to(login_path(url: profile_path))
      assert_nil(session[:user_id])
      assert(@login.reload.revoked?)
    end

    should "refuse the cookie login with someone else's identity" do
      get profile_path, headers: { "X-Fourier-Identity" => "@someoneelse:41chan.net" }

      assert_not_equal(@user.id, session[:user_id])
      assert(@login.reload.revoked?)
    end

    should "still refuse the API key, which never stands for the identity" do
      get profile_path(login: @user.name, api_key: @key.key), as: :json, headers: { "X-Fourier-Identity" => @user.matrix_id }

      assert_response(403)
    end
  end

  context "a lock stored while a request of the same user is running" do
    should "let that request finish and refuse the next one, by cookie" do
      LoginHelp.any_instance.stubs(:standing).returns(answer("locked"))
      login_as(@user)

      perform_enqueued_jobs(only: MatrixStandingJob) { get profile_path }
      assert_response(200)
      assert_equal("locked", @user.reload.matrix_standing)

      get profile_path
      assert_redirected_to(login_path(url: profile_path))
    end

    should "let that request finish and refuse the next one, by API key, until a later good" do
      LoginHelp.any_instance.stubs(:standing).returns(answer("locked"))

      perform_enqueued_jobs(only: MatrixStandingJob) { get_by_key }
      assert_response(200)
      assert_equal("locked", @user.reload.matrix_standing)

      get_by_key
      assert_response(403)

      LoginHelp.any_instance.stubs(:standing).returns(answer("good"))
      travel(MatrixStanding::ASK_EVERY + 1.second) do
        perform_enqueued_jobs(only: MatrixStandingJob) { get_by_key }
        assert_response(403)
        get_by_key
        assert_response(200)
      end
    end
  end
end
