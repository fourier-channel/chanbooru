# frozen_string_literal: true

require "test_helper"

# CLAIM CODES (gallery gift, coordinator #1389 item 3; approved 2026-12-13).
# The Owner issues a one-time code on a held gallery, shown once and kept
# only as a digest, good for 30 days. The creator, signed in with Matrix and
# holding no gallery yet, redeems it on the gallery's own update route, and
# the gallery -- with its claim on the creator tag -- becomes theirs.
class CreatorGalleryClaimCodeTest < ActionDispatch::IntegrationTest
  MXID = "@alpha:41chan.net"

  setup do
    @dir = Dir.mktmpdir("claim-code-prefixes")
    path = File.join(@dir, "creator_prefixes.yml")
    File.write(path, <<~YAML)
      editors: []
      prefixes:
        - {prefix: gccode_, provenance: Test, target_kind: site, target: example.org, scope: all, visible_to: admins}
    YAML
    @was = ENV.fetch("FOURIER_CREATOR_PREFIXES", nil)
    ENV["FOURIER_CREATOR_PREFIXES"] = path
    CreatorPrefixes.reset!

    @owner = create(:owner_user)
    @admin = create(:admin_user)
    @creator = create(:user, matrix_id: MXID, age_check_pending: false)
    post_auth creator_galleries_path, @owner, params: { creator_gallery: { held_tag: "gccode_alpha", title: "Alpha" }}
    @gallery = CreatorGallery.find_by!(slug: "gccode_alpha")
  end

  teardown do
    ENV["FOURIER_CREATOR_PREFIXES"] = @was
    CreatorPrefixes.reset!
    FileUtils.rm_rf(@dir)
  end

  def issue!(user = @owner)
    put_auth creator_gallery_path(@gallery), user, params: { issue_claim_code: "1", format: :json }
    response.parsed_body["code"] if response.successful?
  end

  def redeem(code, user: @creator, identity: MXID, **extra)
    headers = identity ? { "X-Fourier-Identity" => identity } : {}
    put_auth creator_gallery_path(@gallery), user, params: { redeem_claim_code: code, **extra }, headers: headers
  end

  # A nil viewer is a signed-out visitor: the setup signed the Owner in.
  def visit_as(viewer, path)
    return get_auth(path, viewer) if viewer

    reset!
    get(path)
  end

  def harmonic(gallery, name)
    gallery.creator_gallery_harmonics.create!(site: "civitai", url: "https://civitai.com/user/#{name}", title: name, places: CreatorGalleryHarmonic::CONFIG["presets"].first.last)
  end

  context "Issuing a claim code" do
    should "show the code once, keep only its digest, and log it where only admins read" do
      code = issue!

      assert_response :success
      assert_match(/\A[0-9A-Z]{5}(-[0-9A-Z]{5}){3}\z/, code)
      @gallery.reload
      assert_equal(Digest::SHA256.hexdigest(code.delete("-")), @gallery.claim_code_digest)
      assert_not_includes(@gallery.attributes.values.map(&:to_s), code)
      assert_in_delta(30.days.from_now, @gallery.claim_code_expires_at, 1.minute)

      logged = ModAction.where(category: "creator_gallery_gift").sole
      assert_equal(@owner.id, logged.creator_id)
      assert_match(/gccode_alpha/, logged.description)
      assert_no_match(/#{code}/, logged.description)
      assert_includes(ModAction::ADMIN_ONLY_CATEGORIES, :creator_gallery_gift)
    end

    should "show it on a page of its own when asked from the editor" do
      put_auth creator_gallery_path(@gallery), @owner, params: { issue_claim_code: "1" }

      assert_response :success
      assert_select ".modcreator-claim-code", text: /\A[0-9A-Z]{5}(-[0-9A-Z]{5}){3}\z/
    end

    should "replace any code issued before" do
      first = issue!
      second = issue!

      assert_not_equal(first, second)
      redeem(first)
      assert(@gallery.reload.held?)
      redeem(second)
      assert_not(@gallery.reload.held?)
    end

    should "be the Owner's alone" do
      assert_nil(issue!(@admin))
      assert_response 404
      assert_nil(@gallery.reload.claim_code_digest)
    end

    should "be refused on a gallery that is not held" do
      gallery = CreatorGallery.create!(slug: "maple", matrix_id: "@maple:41chan.net")
      put_auth creator_gallery_path(gallery), @owner, params: { issue_claim_code: "1" }

      assert_response 403
      assert_nil(gallery.reload.claim_code_digest)
    end
  end

  context "Redeeming a claim code" do
    setup do
      @code = issue!
      @claim = @gallery.artist_claims.sole
    end

    should "make the gallery and its tag claim theirs, and log it" do
      redeem(@code)

      assert_redirected_to edit_creator_gallery_path(@gallery, view: "identity")
      @gallery.reload
      assert_not(@gallery.held?)
      assert_equal([MXID, @creator.id], [@gallery.matrix_id, @gallery.user_id])
      assert_nil(@gallery.claim_code_digest)
      assert_nil(@gallery.claim_code_expires_at)
      assert_equal(MXID, @gallery.contact)
      assert_equal([@claim.id], @gallery.artist_claims.approved.pluck(:id))
      assert(ArtistClaim.owner?(@creator, @claim.artist))

      logged = ModAction.where(category: "creator_gallery_claim").sole
      assert_equal(@creator.id, logged.creator_id)
      assert_match(/gccode_alpha/, logged.description)
      assert_includes(ModAction::ADMIN_ONLY_CATEGORIES, :creator_gallery_claim)

      get_auth edit_creator_gallery_path(@gallery), @creator, headers: { "X-Fourier-Identity" => MXID }
      assert_response :success
    end

    should "take the code however it is typed" do
      redeem(" #{@code.downcase.delete("-")} ")

      assert_not(@gallery.reload.held?)
    end

    should "refuse a wrong code and leave the gallery held" do
      redeem("AAAAA-AAAAA-AAAAA-AAAAA")

      assert(@gallery.reload.held?)
      assert_equal(@code.delete("-").then { |c| Digest::SHA256.hexdigest(c) }, @gallery.claim_code_digest)
      assert_match(/wrong, expired or already used/, flash[:notice])
      assert_empty(ModAction.where(category: "creator_gallery_claim"))
    end

    should "refuse an expired code" do
      travel(31.days) { redeem(@code) }

      assert(@gallery.reload.held?)
    end

    should "work once" do
      redeem(@code)
      other = create(:user, matrix_id: "@beta:41chan.net")
      redeem(@code, user: other, identity: "@beta:41chan.net")

      assert_equal(MXID, @gallery.reload.matrix_id)
    end

    should "need a verified Matrix identity" do
      redeem(@code, identity: nil)

      assert_response 403
      assert(@gallery.reload.held?)
    end

    context "for an account that already has a gallery" do
      setup do
        @own = CreatorGallery.create!(slug: "alpha", matrix_id: MXID, user: @creator, title: "Own")
      end

      should "show what replacing it would do, changing nothing yet" do
        redeem(@code)

        assert_response :success
        assert_select "form input[type=hidden][name=replace_gallery][value=?]", @own.id.to_s
        assert_select "form input[type=hidden][name=redeem_claim_code]"
        assert_select ".modcreator-replace", text: /Carried over: .*the address alpha/
        assert_select "button[name=confirm_replace]:not([disabled])"
        assert(@gallery.reload.held?)
        assert(CreatorGallery.exists?(@own.id))
        assert_empty(ModAction.where(category: "creator_gallery_claim"))
      end

      should "replace it once confirmed, at the old address" do
        redeem(@code, replace_gallery: @own.id, confirm_replace: "1")

        assert_redirected_to edit_creator_gallery_path("alpha", view: "identity")
        assert_not(CreatorGallery.exists?(@own.id))
        assert_equal(["alpha", MXID], @gallery.reload.then { [it.slug, it.matrix_id] })
        assert_match(/took the place of your old gallery/, flash[:notice])
      end

      should "show nothing for a wrong code" do
        redeem("AAAAA-AAAAA-AAAAA-AAAAA")

        assert_response :redirect
        assert_match(/wrong, expired or already used/, flash[:notice])
        assert(CreatorGallery.exists?(@own.id))
      end

      should "refuse to replace a gallery that is someone else's" do
        other = CreatorGallery.create!(slug: "beta", matrix_id: "@beta:41chan.net")
        redeem(@code, replace_gallery: other.id, confirm_replace: "1")

        assert(CreatorGallery.exists?(other.id))
        assert(@gallery.reload.held?)
      end

      should "make the creator pick which Tuner channels stay shown when the two together pass the cap" do
        held = [harmonic(@gallery, "c")]
        own = %w[a b d e f].map { |n| harmonic(@own, n) }
        redeem(@code)

        assert_response :success
        assert_select "input[type=checkbox][name='keep_harmonics[]']", 6
        assert_select "input[type=checkbox][name='keep_harmonics[]'][checked]", 0
        assert_select "button[name=confirm_replace][disabled]"

        keep = (held + own).first(5).map(&:id)
        redeem(@code, replace_gallery: @own.id, confirm_replace: "1", keep_harmonics: keep)

        assert_not(@gallery.reload.held?)
        assert_equal(keep.sort, @gallery.creator_gallery_harmonics.select(&:shown).map(&:id).sort)
      end

      should "show the page again with the refusal when the pick is over the cap" do
        harmonics = [harmonic(@gallery, "c")] + %w[a b d e f].map { |n| harmonic(@own, n) }
        redeem(@code, replace_gallery: @own.id, confirm_replace: "1", keep_harmonics: harmonics.map(&:id))

        assert_response 422
        assert_select ".modcreator-replace", text: /Choose which 5/
        assert(@gallery.reload.held?)
      end
    end

    should "end build-as on the next request" do
      redeem(@code)
      get_auth edit_creator_gallery_path(@gallery, build_as: "1"), @owner

      assert_response 403
    end
  end

  context "The Claim Pool, asked for a held gallery's tag" do
    should "send the creator to the claim code rather than call the tag another creator's" do
      as(@owner) { create(:post, tag_string: "artist:gccode_alpha") }
      own = CreatorGallery.create!(slug: "alpha", matrix_id: MXID, user: @creator)
      CreatorPrefixes.stubs(:hidden_for?).returns(false)

      _, outcome, reason = CreatorClaimRequest.judge(own, @creator, "gccode_alpha")

      assert_equal(CreatorClaimRequest::REFUSED, outcome)
      assert_match(/held for its creator .* claim code/, reason)
    end
  end

  # To anyone but the Owner a held gallery is not there: every action answers
  # exactly as a slug with no gallery does, and the list leaves it out. A
  # visitor signed in with Matrix gets that same answer with the claim box on
  # it, at any address, so the creator can claim and a stranger learns nothing.
  context "A held gallery, to anyone but the Owner" do
    setup do
      @member = create(:user)
      @open = CreatorGallery.create!(slug: "maple", matrix_id: "@maple:41chan.net", title: "Maple")
    end

    should "be left out of the list, which still lists the rest" do
      [nil, @member, @admin, @creator].each do |viewer|
        visit_as(viewer, creator_galleries_path)

        assert_response :success
        assert_no_match(/gccode_alpha/, response.body, "listed to #{viewer&.level_string || "a signed-out visitor"}")
        assert_select "a[href=?]", creator_gallery_path(@open)
      end
    end

    should "be listed to the Owner" do
      get_auth creator_galleries_path, @owner

      assert_select "a[href=?]", creator_gallery_path(@gallery)
    end

    should "leave out a private page under a creator tag hidden from the viewer" do
      CreatorGallery.create!(slug: "gccode_beta", matrix_id: "@beta:41chan.net", page_private: true)

      get_auth creator_galleries_path, @member
      assert_no_match(/gccode_beta/, response.body)

      get_auth creator_galleries_path, @admin
      assert_select "a[href=?]", creator_gallery_path("gccode_beta")
    end

    should "list a private page under a hidden creator tag to a viewer the page lets in" do
      beta = CreatorGallery.create!(slug: "gccode_beta", matrix_id: "@beta:41chan.net", page_private: true)
      CreatorUserRule.set!(beta, @member, rule: CreatorUserRule::ALLOW, by: @owner)

      get_auth creator_galleries_path, @member

      assert_select "a[href=?]", creator_gallery_path("gccode_beta")
    end

    should "refuse a request carrying an API key as a claim identity, on the page and on the redeem" do
      code = issue!
      key = create(:api_key, user: @creator)
      reset!

      by_key = { login: @creator.name, api_key: key.key }
      identity = { "X-Fourier-Identity" => MXID }

      # A key is refused on an HTML page before the gallery is asked, and
      # the JSON page answers as an address with no gallery.
      get creator_gallery_path(@gallery), params: by_key, headers: identity
      assert_response 401
      assert_select "input[name=redeem_claim_code]", 0

      get creator_gallery_path(@gallery, format: :json), params: by_key, headers: identity
      assert_response 404

      # The key goes in the query string, where the session loader reads it:
      # in the body it is no API request at all, only a signed-out one.
      put creator_gallery_path(@gallery, format: :json, **by_key), params: { redeem_claim_code: code }, headers: identity
      assert_response 403
      assert_equal "Sign in with Matrix, as the account this gallery is for, and to the booru, then enter the code again.", response.parsed_body["message"]
      assert(@gallery.reload.held?)
    end

    should "answer every page as an address with no gallery does" do
      [nil, @member, @admin, @creator].each do |viewer|
        %w[gccode_alpha gccode_nobody].each do |slug|
          visit_as(viewer, creator_gallery_path(slug))

          assert_response 404
          assert_select "input[name=redeem_claim_code]", 0
        end
      end
    end

    should "answer the editor, a write and a join request as an address with no gallery does" do
      get_auth edit_creator_gallery_path(@gallery), @admin
      assert_response 404

      post_auth creator_gallery_add_post_path(@gallery), @admin, params: { post_id: 1, band: "hero", format: :json }
      assert_response 404

      put_auth creator_gallery_path(@gallery), @member, params: { join_group: 1 }
      assert_response 404
    end

    should "offer the code box at any address to a visitor signed in with Matrix, still as a 404" do
      %w[gccode_alpha gccode_nobody].each do |slug|
        get_auth creator_gallery_path(slug), @creator, headers: { "X-Fourier-Identity" => MXID }

        assert_response 404
        assert_select "form[action=?] input[name=redeem_claim_code]", creator_gallery_path(slug)
        assert_no_match(/Alpha/, response.body)
      end
    end

    should "open to the Owner" do
      get_auth creator_gallery_path(@gallery), @owner

      assert_response :success
    end

    should "be claimed from the code box like any gallery" do
      code = issue!
      redeem(code)

      assert_not(@gallery.reload.held?)
    end

    should "refuse a code entered at an address with no gallery as a wrong one" do
      code = issue!
      put_auth creator_gallery_path("gccode_nobody"), @creator, params: { redeem_claim_code: code }, headers: { "X-Fourier-Identity" => MXID }

      assert_redirected_to creator_gallery_path("gccode_nobody")
      assert_equal(CreatorGallery::CLAIM_CODE_REFUSED, flash[:notice])
      assert(@gallery.reload.held?)
    end

    should "ask for Matrix and the booru at an address with no gallery as at a held one" do
      put_auth creator_gallery_path("gccode_nobody"), @creator, params: { redeem_claim_code: "AAAAA-AAAAA-AAAAA-AAAAA" }

      assert_response 403
      assert_match(/Sign in with Matrix, as the account this gallery is for/, response.body)
    end
  end
end
