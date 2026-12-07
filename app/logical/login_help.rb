# frozen_string_literal: true

# The booru's two calls to fourier-auth for LOGIN HELP (contract, board #535;
# design fourier-auth docs/login-help.md): POST <fourier_auth_internal_url>/login
# with the shared secret in X-Fourier-Login-Help and a JSON body.
#
#   aids   when staff open a request: what MAS and the side panel say about
#          the account (registered day, sessions, last active, Voice+ ...).
#          No message text and no tags are in it.
#   issue  ONLY when an admin approves: a one-time link for the account. The
#          link is handed back to be shown to that admin once; nothing here
#          or in the caller stores or logs it.
#
# FAIL LOUDLY (memory fail-loudly-no-fallbacks): no secret, a refusal, a
# timeout, or an answer of the wrong shape is a Failure carrying fourier-auth's
# own words, which name their fix.
class LoginHelp
  class Failure < StandardError; end

  Issued = Data.define(:link, :expires_at)

  TIMEOUT = 10
  HEADER = "X-Fourier-Login-Help"
  NOT_SET = "Login Help's calls to fourier-auth are off. Fix: set DANBOORU_FOURIER_LOGIN_HELP_SECRET in the booru's .env.local " \
            "to fourier-auth's LOGIN_HELP_SECRET (declared in fourier-secrets), then recreate the booru."

  def initialize(url: Danbooru.config.fourier_auth_internal_url, secret: Danbooru.config.fourier_login_help_secret, http: Danbooru::Http.internal)
    @url = "#{url.to_s.chomp("/")}/login"
    @secret = secret.to_s
    @http = http
  end

  def aids(username)
    ask(op: "aids", username: username)
  end

  def issue(username, request_id:, sign_out_all:)
    data = ask(op: "issue", username: username, request_id: request_id, sign_out_all: sign_out_all)
    raise Failure, "fourier-auth answered an issue without an https link and expires_at. Fix: check fourier-auth's LOGIN_HELP settings" unless data["link"].to_s.start_with?("https://") && data["expires_at"].present?

    Issued.new(link: data["link"], expires_at: Time.zone.parse(data["expires_at"]))
  end

  private

  def ask(**body)
    raise Failure, NOT_SET if @secret.blank?

    response = @http.timeout(TIMEOUT).no_follow.headers(HEADER => @secret, Accept: "application/json").post(@url, json: body)
    raise Failure, "fourier-auth did not answer (#{response.code}). Fix: check that fourier-auth is up and on the booru's network" if response.code.in?(590..599)

    data = JSON.parse(response.body.to_s)
    raise Failure, "fourier-auth answered #{response.code} with JSON that is not an object" unless data.is_a?(Hash)
    raise Failure, "fourier-auth refused (#{response.code}): #{data["error"].presence || "no reason given"}" unless response.code == 200

    data
  rescue JSON::ParserError
    raise Failure, "fourier-auth answered #{response.code} with something that is not JSON. Fix: check that #{@url} is fourier-auth"
  end
end
