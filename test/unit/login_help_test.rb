# frozen_string_literal: true

require "test_helper"

# LoginHelp: the booru's two calls to fourier-auth for Login Help (contract,
# board #535): aids when staff open a request, issue when an admin approves.
class LoginHelpTest < ActiveSupport::TestCase
  BASE = "http://fourier-auth:8010"
  SECRET = "test-login-help-secret"

  setup do
    @http = TimedLinksHelper::FakeSamplingHttp.new
    @help = LoginHelp.new(url: BASE, secret: SECRET, http: @http)
  end

  should "ask nothing and name the remedy when the secret is not set" do
    error = assert_raises(LoginHelp::Failure) { LoginHelp.new(url: BASE, secret: nil, http: @http).aids("walkprobe") }

    assert_match(/DANBOORU_FOURIER_LOGIN_HELP_SECRET/, error.message)
    assert_empty(@http.calls)
  end

  should "ask for the aids with the secret header, and hand back what fourier-auth answered" do
    @http.answer({ exists: true, registered_day: "2026-12-07", signed_in_sessions: 0 })

    assert_equal({ "exists" => true, "registered_day" => "2026-12-07", "signed_in_sessions" => 0 }, @help.aids("walkprobe"))
    call = @http.calls.sole
    assert_equal([:post, "#{BASE}/login", { op: "aids", username: "walkprobe" }], [call[:method], call[:url], call[:options][:json]])
    assert_equal(SECRET, call[:headers]["X-Fourier-Login-Help"])
  end

  should "issue a link for a request, signing out everywhere only when asked" do
    @http.answer({ link: "https://auth.example.net/login?help#tok", expires_at: "2026-12-08T20:00:00.000Z" })
    issued = @help.issue("walkprobe", request_id: 42, sign_out_all: false)

    assert_equal("https://auth.example.net/login?help#tok", issued.link)
    assert_equal(Time.zone.parse("2026-12-08T20:00:00Z"), issued.expires_at)
    assert_equal({ op: "issue", username: "walkprobe", request_id: 42, sign_out_all: false }, @http.calls.sole[:options][:json])
  end

  should "refuse a link that is not https" do
    @http.answer({ link: "http://auth.example.net/login?help#tok", expires_at: "2026-12-08T20:00:00Z" })

    assert_raises(LoginHelp::Failure) { @help.issue("walkprobe", request_id: 1, sign_out_all: false) }
  end

  should "carry fourier-auth's own words and fix on a refusal" do
    { 404 => "no account by that name. Fix: check the spelling", 409 => "that account is deactivated. Fix: reactivate it",
      403 => "wrong Login Help secret. Fix: the booru's", 503 => "Login Help is not switched on here. Fix: LOGIN_HELP=on" }.each do |status, said|
      @http.answer({ error: said }, status: status)
      error = assert_raises(LoginHelp::Failure) { @help.issue("walkprobe", request_id: 1, sign_out_all: false) }

      assert_includes(error.message, said, "status #{status}")
    end
  end

  should "say fourier-auth did not answer when the connection fails" do
    @http.answer("", status: 599)

    assert_match(/did not answer/, assert_raises(LoginHelp::Failure) { @help.aids("walkprobe") }.message)
  end
end
