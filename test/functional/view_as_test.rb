require "test_helper"

# "View as others" on a post page (coordinator #1727, #1732; the Developer,
# 2026-12-13): ?view_as=member draws the page as a signed-in Member who is not
# the post's creator sees it, ?view_as=visitor as a signed-out visitor does.
# The parameter only takes away: every test asks both directions -- the
# creator sees their data without it and loses it with it, and a viewer who
# never had the data gains nothing by passing it.
class ViewAsTest < ActionDispatch::IntegrationTest
  CREATOR = "@alice:41chan.net"
  AS_CREATOR = { "X-Fourier-Identity" => CREATOR }.freeze
  SECRET = "a secret prompt"

  def payload
    JSON.parse(css_select(".modulation").first["data-payload"])
  end

  setup do
    @post = create(:post, rating: "g")
    FourierPostCreator.create!(post: @post, mxid: CREATOR, recorded_by: @post.uploader_id)
    FourierGenerationMetadata.create!(md5: @post.md5, raw_md5: SecureRandom.hex(16), source: "matrix", poster: CREATOR, fields: { "png:parameters" => SECRET })
  end

  context "the creator" do
    should "be offered the toggle on their own post, and nobody else" do
      get post_path(@post, preset: "modulation"), headers: AS_CREATOR
      assert_response :success
      assert_not_nil payload["generation"], "control: the creator sees their data"
      assert_select "[data-act='view-as'] a[href*='view_as=member']", 1
      assert_select "[data-act='view-as'] a[href*='view_as=visitor']", 1

      reset!
      get_auth post_path(@post, preset: "modulation"), create(:user)
      assert_response :success
      assert_select "[data-act='view-as']:not([hidden])", 0
    end

    should "lose the creator-only data as a member, with a banner and a way back" do
      get post_path(@post, preset: "modulation", view_as: "member"), headers: AS_CREATOR
      assert_response :success
      assert_nil payload["generation"]
      assert_not_includes response.body, SECRET
      assert_select ".view-as-banner", text: /You are seeing this page as others see it: a signed-in member who is not its creator\./
      assert_select ".view-as-banner a[href='#{post_path(@post)}']", text: "Back to your own view"
      assert_includes payload["url"], "view_as=member", "a step to the next post stays in the mode"
      assert_equal "member", payload["view_as"]
      assert_select "[data-view-as=member]", 1
      assert_select "#edit", 0, "nothing is edited as a stand-in"
    end

    should "lose the creator-only data as a visitor, with a banner" do
      get post_path(@post, preset: "modulation", view_as: "visitor"), headers: AS_CREATOR
      assert_response :success
      assert_nil payload["generation"]
      assert_not_includes response.body, SECRET
      assert_select ".view-as-banner", text: /You are seeing this page as others see it: a signed-out visitor\./
    end

    should "lose it in the navigation payload too" do
      get post_modulation_path(@post), headers: AS_CREATOR, as: :json
      assert_not_nil response.parsed_body["generation"], "control"
      %w[member visitor].each do |mode|
        get post_modulation_path(@post, view_as: mode), headers: AS_CREATOR, as: :json
        assert_response :success
        assert_nil response.parsed_body["generation"], mode
        assert_not_includes response.body, SECRET
      end
    end
  end

  context "a post a visitor cannot open" do
    setup do
      @uploader = create(:user)
      @nsfw = create(:post, rating: "q", uploader: @uploader)
    end

    should "say so, with its rating, instead of drawing it" do
      get_auth post_path(@nsfw, preset: "modulation"), @uploader
      assert_response :success
      assert_select ".modulation", 1, "control: its uploader sees it"

      get_auth post_path(@nsfw, preset: "modulation", view_as: "visitor"), @uploader
      assert_response :success
      assert_select ".modulation", 0
      assert_select ".view-as-banner .view-as-absent", text: /A signed-out visitor cannot open this post: its rating is Questionable, and signed-out visitors see General and Sensitive posts only\./
    end

    # A test database's few posts are all among the newest, which signed-out
    # visitors may open; the door's own answer is MembersOnly's.
    should "say so when signed-out visitors were never shown it" do
      get_auth post_path(@post, preset: "modulation", view_as: "visitor"), @uploader
      assert_select ".view-as-banner .view-as-absent", 0, "control: the newest posts open signed out"

      MembersOnly.stubs(:anonymous_shown_post?).returns(false)
      get_auth post_path(@post, preset: "modulation", view_as: "visitor"), @uploader
      assert_response :success
      assert_select ".modulation", 0
      assert_select ".view-as-banner .view-as-absent", text: /signed-out visitors open a post only from a page that showed it to them/
    end
  end

  context "a viewer who is not the creator" do
    should "gain nothing by passing the parameter" do
      admin = create(:admin_user)
      %w[member visitor].each do |mode|
        get_auth post_path(@post, preset: "modulation", view_as: mode), admin
        assert_response :success
        assert_not_includes response.body, SECRET, mode
      end
    end

    # Safe mode draws an Explicit post's page with the picture withheld; as a
    # member stand-in, a locked account keeps its safe mode and the post is
    # not drawn at all.
    should "never see a post they could not see without it" do
      locked = create(:user, age_check_pending: true)
      nsfw = create(:post, rating: "e")
      get_auth post_modulation_path(nsfw), locked, as: :json
      assert_response :success
      assert_nil response.parsed_body.dig("media", "src"), "control: safe mode withholds the picture"
      get_auth post_path(nsfw, preset: "modulation", view_as: "member"), locked
      assert_response :success
      assert_select ".modulation", 0
      assert_select ".view-as-absent", text: /its rating is Explicit, and safe mode shows General and Sensitive posts only/
      get_auth post_modulation_path(nsfw, view_as: "member"), locked, as: :json
      assert_response 404
    end

    should "stay in safe mode as a member stand-in when their account is" do
      locked = create(:user, age_check_pending: true)
      view_as = ViewAs.for("member", viewer: locked, request: ActionDispatch::TestRequest.create, safe_mode: true)
      assert view_as.run { CurrentUser.safe_mode? }
      assert_nil view_as.viewer.id
      assert_operator view_as.viewer.level, :<=, User::Levels::MEMBER
    end
  end

  should "ignore a mode it does not know" do
    get post_path(@post, preset: "modulation", view_as: "admin"), headers: AS_CREATOR
    assert_response :success
    assert_not_nil payload["generation"]
    assert_select ".view-as-banner", 0
  end

  # THE CANARY'S SELF-TEST (coordinator #1785; #1800 condition 2): beside
  # "Send me a test alert", the banner shows what asking for the creator's own
  # data as the stand-in handed back -- nothing -- so the creator watches the
  # refusal on screen and the alert arrive in Matrix.
  context "the canary's self-test" do
    setup do
      @gallery = CreatorGallery.create!(slug: "alice", matrix_id: CREATOR)
      FourierTagSource.create!(post: @post, tag: "secret_tag", source: FourierTagSource::CREATOR, status: FourierTagSource::APPROVED, public: false, created_at: Time.current)
    end

    should "offer the creator a test alert, beside what their data answered the stand-in" do
      get post_path(@post, preset: "modulation", view_as: "member"), headers: AS_CREATOR
      assert_response :success
      assert_select ".view-as-banner form[action='#{creator_gallery_path(@gallery)}'] input[name=canary_test]", 1
      assert_select ".view-as-banner form input[name=post_id][value='#{@post.id}']", 1
      assert_select ".view-as-banner .view-as-asked", text: "Asked as them for this post's creator-only data (its generation data and its private tags): nothing came back."
    end

    should "say where the last test alert is" do
      alert = CreatorCanaryAlert.self_test!(@gallery)
      get post_path(@post, preset: "modulation", view_as: "visitor"), headers: AS_CREATOR
      assert_select ".view-as-banner .view-as-canary", text: /Your test alert, asked at \d\d:\d\d UTC: not sent yet/

      alert.update!(state: "sent", event_id: "$e", sent_at: Time.zone.now)
      get post_path(@post, preset: "modulation", view_as: "visitor"), headers: AS_CREATOR
      assert_select ".view-as-banner .view-as-canary", text: /Your test alert, asked at \d\d:\d\d UTC: sent to you in Matrix at \d\d:\d\d UTC\./
    end

    should "offer no test alert to a viewer who is not the creator" do
      get_auth post_path(@post, preset: "modulation", view_as: "member"), create(:user)
      assert_response :success
      assert_select ".view-as-banner", 1
      assert_select ".view-as-banner input[name=canary_test]", 0
    end
  end
end
