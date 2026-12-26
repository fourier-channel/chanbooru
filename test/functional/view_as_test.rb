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

  def tunnel_post(tags, creator: nil, **)
    post = as(@tunnel) { as_the_jail { create(:post, uploader: @tunnel, tag_string: tags, rating: "g", md5: SecureRandom.hex(16), **) } }
    FourierPostCreator.create!(post: post, mxid: creator, recorded_by: @tunnel.id) if creator
    post
  end

  # Every neighbour the post view's payload hands this viewer.
  def candidate_ids(post, user, **params)
    get_auth post_modulation_path(post, format: :json, **params), user
    assert_response :success
    response.parsed_body.fetch("candidates").keys.map(&:to_i)
  end

  def block_the_asker
    CreatorUserRule.set!(@maple_gallery, @asker, rule: CreatorUserRule::BLOCK, by: @maple)
    CreatorVisibility.forget!
  end

  def random_preset
    get_auth post_modulation_path(@centre, format: :json, q: "vanl", view_as: "member"), @asker
    assert_response :success
    response.parsed_body.fetch("presets").find { it["key"] == "random" }
  end

  def random_ids(preset)
    (preset["prev_candidates"] + preset["next_candidates"]).pluck("id")
  end

  # Which of the two children the page names anywhere: the family strip, the
  # flanks and the payload alike ("the lists drawn for either stand-in").
  def named_on_page(mode)
    get_auth post_path(@centre, preset: "modulation", view_as: mode), @asker
    assert_response :success
    [@open.id, @blocked.id].select { |id| response.body.match?(%r{(/posts/|data-id=.|"id":)#{id}\b}) }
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

    # Safe mode withholds an Explicit post by every single-post door; as a
    # member stand-in, a locked account keeps its safe mode and the post is
    # not drawn at all.
    should "never see a post they could not see without it" do
      locked = create(:user, age_check_pending: true)
      nsfw = create(:post, rating: "e")
      get_auth post_modulation_path(nsfw), locked, as: :json
      assert_response 404, "control: safe mode withholds the post"
      get_auth post_path(nsfw, preset: "modulation", view_as: "member"), locked
      assert_response 404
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

  # The member stand-in has no id. Every relation a creator keeps is by
  # account id, so the stand-in must neither escape a rule that names the
  # asker (a creator-wide block) nor match the galleries no account is
  # linked to (user_id NULL), as their owner.
  context "the neighbours drawn for a member stand-in" do
    setup do
      CreatorPrefixes.reset!
      @tunnel = create(:builder_user, name: "tunnel")
      @admin = create(:admin_user)
      @asker = create(:user)
      @before = tunnel_post("vanb")
    end

    teardown do
      CreatorPrefixes.reset!
    end

    should "leave out every post of a creator who blocked the asker" do
      maple = create(:user)
      gallery = CreatorGallery.create!(matrix_id: "@maple:41chan.net", slug: "maple-va", user: maple)
      blocked = tunnel_post("vanb", creator: "@maple:41chan.net")
      centre = tunnel_post("vanb")
      CreatorVisibility.forget!
      assert_includes candidate_ids(centre, @asker, view_as: "member"), blocked.id, "control: unblocked, it is a neighbour"

      CreatorUserRule.set!(gallery, @asker, rule: CreatorUserRule::BLOCK, by: maple)
      CreatorVisibility.forget!
      assert_not_includes candidate_ids(centre, @asker), blocked.id, "control: the asker's own view leaves it out"
      ids = candidate_ids(centre, @asker, view_as: "member")
      assert_includes ids, @before.id, "fixture: the neighbours were built"
      assert_not_includes ids, blocked.id

      view_as = ViewAs.for("member", viewer: @asker, request: ActionDispatch::TestRequest.create, safe_mode: false)
      assert view_as.run { blocked.hidden_from?(CurrentUser.user) }, "every list hidden_from? guards drops it, the family strip included"
      assert_not view_as.run { @before.hidden_from?(CurrentUser.user) }
    end

    should "leave out what a gallery no account is linked to holds, and own nothing" do
      fern = CreatorGallery.create!(matrix_id: "@fern:41chan.net", slug: "fern-va")
      fern.set_default_audience!("private", by: @admin)
      private_post = tunnel_post("vanb", creator: "@fern:41chan.net")
      CreatorGallery.create!(matrix_id: "@reed:41chan.net", slug: "reed-va")
      gated = tunnel_post("vanb child", creator: "@reed:41chan.net")
      held = CreatorGallery.create!(matrix_id: "@rain:41chan.net", slug: "rain-va")
      artist = as(@admin) { create(:artist, name: "aichan_rain") }
      ArtistClaim.create!(artist: artist, creator_gallery: held, by_review: true).tap { it.approve!(by: @admin) }
      prefixed = tunnel_post("vanb aichan_rain")
      centre = tunnel_post("vanb")
      CreatorVisibility.forget!
      withheld = [private_post.id, gated.id, prefixed.id]

      assert_empty candidate_ids(centre, @asker) & withheld, "control: the asker's own view leaves them out"
      ids = candidate_ids(centre, @asker, view_as: "member")
      assert_includes ids, @before.id, "fixture: the neighbours were built"
      assert_empty ids & withheld

      stand_in = ViewAs.for("member", viewer: @asker, request: ActionDispatch::TestRequest.create, safe_mode: false).viewer
      assert_empty ArtistClaim.held_by(stand_in)
      assert_empty CreatorTagRelease.owned_names(stand_in)
      assert_empty CreatorVisibility.widened_post_ids_for(stand_in)
      assert_equal CreatorVisibility::HIDDEN, CreatorVisibility.decide(private_post, stand_in)
    end

    should "ask nothing about the galleries the member stand-in manages" do
      CreatorGallery.create!(matrix_id: "@fern:41chan.net", slug: "fern-vm")
      stand_in = ViewAs.for("member", viewer: @asker, request: ActionDispatch::TestRequest.create, safe_mode: false).viewer
      CreatorVisibility.forget!
      CreatorControl.expects(:controller_gallery_ids).never
      assert_nil PostSurface.new(post: @before, viewer: stand_in).audience_payload
    end
  end

  # Both stand-ins, in every list the page draws: the random preset and the
  # family strip as well as the flanks. A creator's block names the asker, so
  # neither stand-in gets past it. Random keeps no trail for a stand-in:
  # nothing is written as them, to a settings row or to the asker's session.
  # A visitor has no neighbours at all (PostSurface#can_browse?), so random
  # is the member stand-in's alone; the visitor keeps the family strip.
  context "the lists drawn for either stand-in" do
    setup do
      CreatorPrefixes.reset!
      @tunnel = create(:builder_user, name: "tunnel")
      @asker = create(:user)
      @maple = create(:user)
      @maple_gallery = CreatorGallery.create!(matrix_id: "@maple:41chan.net", slug: "maple-vl", user: @maple)
      CreatorGallery.create!(matrix_id: "@oak:41chan.net", slug: "oak-vl", user: create(:user))
      @centre = tunnel_post("vanl", creator: "@oak:41chan.net")
      @open = tunnel_post("vanl", creator: "@oak:41chan.net", parent_id: @centre.id)
      @blocked = tunnel_post("vanl", creator: "@maple:41chan.net", parent_id: @centre.id)
      CreatorVisibility.forget!
    end

    teardown do
      CreatorPrefixes.reset!
    end

    should "draw random's neighbours, write nothing, and leave out a creator who blocked the asker" do
      assert_equal [@open.id, @blocked.id].sort, random_ids(random_preset).sort, "control: unblocked, the member stand-in is offered both"

      block_the_asker
      assert_no_difference -> { ModulationSetting.count } do
        preset = random_preset
        assert_not preset["unavailable"]
        assert_equal 0, preset["history"]
        assert_equal [@open.id], random_ids(preset)
        assert_nil request.session[RandomTrail::SESSION_KEY], "member: nothing in the asker's session"

        get_auth post_modulation_path(@centre, format: :json, q: "vanl", view_as: "visitor"), @asker
        assert_response :success
        assert_empty response.parsed_body["presets"], "a visitor walks nowhere, random included"
        assert_empty response.parsed_body["candidates"]
        assert_nil request.session[RandomTrail::SESSION_KEY], "visitor: nothing in the asker's session"
      end
      assert ModulationSetting.find_by(user_id: @asker.id)&.random_trails.blank?, "no trail kept for the asker either"
    end

    should "leave a creator who blocked the asker out of the family strip and the flanks" do
      %w[member visitor].each do |mode|
        assert_equal [@open.id, @blocked.id], named_on_page(mode), "control: unblocked, the #{mode} page names both"
      end

      block_the_asker
      assert_equal [@open.id], named_on_page(nil), "control: the asker's own page leaves it out"
      assert_equal [@open.id], named_on_page("member")
      assert_equal [@open.id], named_on_page("visitor")
      ids = candidate_ids(@centre, @asker, view_as: "member")
      assert_includes ids, @open.id, "fixture: the member neighbours were built"
      assert_not_includes ids, @blocked.id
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
