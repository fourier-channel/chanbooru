# frozen_string_literal: true

require "test_helper"

# BUILD-AS (gallery gift, coordinator #1386-#1394; the Developer's rulings
# 2026-12-13). The Owner builds a gallery for a creator known only by their
# creator tag -- a HELD gallery, with no Matrix ID yet -- seeing exactly what
# that creator will see once they claim it: a new Member who owns the tag,
# every rating (ruling A), nothing of the Owner's own reach. Every page and
# write of a held gallery's editor runs as that viewer; asking for it on any
# other gallery is refused.
class CreatorGalleryBuildAsTest < ActionDispatch::IntegrationTest
  setup do
    @dir = Dir.mktmpdir("build-as-prefixes")
    path = File.join(@dir, "creator_prefixes.yml")
    File.write(path, <<~YAML)
      editors: []
      prefixes:
        - {prefix: gbadm_, provenance: Test, target_kind: site, target: example.org, scope: all, visible_to: admins}
    YAML
    @was = ENV.fetch("FOURIER_CREATOR_PREFIXES", nil)
    ENV["FOURIER_CREATOR_PREFIXES"] = path
    CreatorPrefixes.reset!

    @owner = create(:owner_user)
    @admin = create(:admin_user)
    gated = Danbooru.config.restricted_tags.first
    as(@owner) do
      @own_g = create(:post, tag_string: "artist:gbadm_alpha", rating: "g")
      @own_e = create(:post, tag_string: "artist:gbadm_alpha", rating: "e")
      # Also under another creator's hidden tag: the Owner sees it, a Member does not.
      @cotag = create(:post, tag_string: "artist:gbadm_alpha artist:gbadm_beta", rating: "g")
      # Under a restricted tag: the same.
      @gated = create(:post, tag_string: "artist:gbadm_alpha #{gated}", rating: "g")
    end
    CreatorVisibility.forget!
  end

  teardown do
    ENV["FOURIER_CREATOR_PREFIXES"] = @was
    CreatorPrefixes.reset!
    FileUtils.rm_rf(@dir)
  end

  def hold!(tag = "gbadm_alpha")
    post_auth creator_galleries_path, @owner, params: { creator_gallery: { held_tag: tag, title: "Alpha" }}
    CreatorGallery.find_by(slug: tag)
  end

  def candidate_ids(gallery, user, **params)
    get_auth edit_creator_gallery_path(gallery, format: :json), user, params: { tags: "" }.merge(params)
    assert_response :success
    response.parsed_body["slides"].pluck("id")
  end

  context "Holding a gallery" do
    should "make a private gallery with no Matrix ID, holding an approved claim on the tag" do
      gallery = hold!

      assert_redirected_to edit_creator_gallery_path(gallery)
      assert(gallery.held?)
      assert_nil(gallery.matrix_id)
      assert_nil(gallery.user_id)
      assert(gallery.page_private?)
      claim = gallery.artist_claims.sole
      assert_equal(["gbadm_alpha", ArtistClaim::APPROVED, @owner.id], [claim.tag_name, claim.status, claim.approver_id])
      assert(claim.by_review?)
    end

    should "be the Owner's alone" do
      post_auth creator_galleries_path, @admin, params: { creator_gallery: { held_tag: "gbadm_alpha" }}

      assert_response 403
      assert_nil(CreatorGallery.find_by(slug: "gbadm_alpha"))
    end

    should "refuse a tag that is not a locked creator tag, naming why" do
      post_auth creator_galleries_path, @owner, params: { creator_gallery: { held_tag: "plain_name" }}

      assert_response 422
      assert_nil(CreatorGallery.find_by(slug: "plain_name"))
      assert_match(/not a locked creator tag/, response.body)
    end

    should "refuse a tag another gallery already holds" do
      hold!
      post_auth creator_galleries_path, @owner, params: { creator_gallery: { held_tag: "gbadm_alpha" }}

      assert_response 422
      assert_equal(1, CreatorGallery.where(slug: "gbadm_alpha").count)
    end
  end

  context "A held gallery's editor" do
    setup do
      @gallery = hold!
    end

    should "offer what the creator will see, not what the Owner sees" do
      assert_equal([@cotag.id, @own_e.id, @own_g.id].sort, CreatorGalleryLayout.new(@gallery).candidates([], @owner)[:slides].pluck(:id).sort)
      assert_equal([@own_g.id, @own_e.id].sort, candidate_ids(@gallery, @owner).sort)
    end

    should "be the same view the creator gets once the gallery is theirs" do
      built = candidate_ids(@gallery, @owner).sort

      creator = create(:user, age_check_pending: false)
      @gallery.update!(matrix_id: "@alpha:41chan.net", user: creator, held_since: nil)
      CreatorVisibility.forget!
      assert_equal(built, CreatorGalleryLayout.new(@gallery).candidates([], creator)[:slides].pluck(:id).sort)
    end

    # The pin (gallery gift item 6): what the editor draws and offers -- its
    # slides and its tag palette -- is the same for the Owner building the
    # gallery as for its creator opening it once it is theirs, in every
    # interface.
    should "draw the same editor for the Owner building it as for its creator, in every interface" do
      @gallery.update!(settings: { "hero" => { "tags" => %w[gbadm_alpha] }, "layout" => "4" })
      [@own_g, @own_e].each do |post|
        post_auth creator_gallery_add_post_path(@gallery), @owner, params: { post_id: post.id, band: "hero", format: :json }
        assert_response :success
      end

      editor = lambda do |user, preset, **headers|
        get_auth edit_creator_gallery_path(@gallery), user, params: { preset: preset }, headers: headers
        assert_response :success
        data = JSON.parse(Nokogiri::HTML5(response.body).at_css("[data-editor]")["data-editor"])
        { slides: data["slides"].pluck("id").sort, palette: data["palette"] }
      end
      presets = InterfaceRecordingHelper::INTERFACES
      built = presets.index_with { |preset| editor.call(@owner, preset) }
      assert_equal([@own_e.id, @own_g.id].sort, built.values.first[:slides])

      creator = create(:user, age_check_pending: false)
      @gallery.update!(matrix_id: "@alpha:41chan.net", user: creator, held_since: nil)
      CreatorVisibility.forget!
      theirs = presets.index_with { |preset| editor.call(creator, preset, "X-Fourier-Identity" => "@alpha:41chan.net") }
      assert_equal(theirs, built)
    end

    should "refuse to place a post the creator could not see" do
      @gallery.update!(settings: { "hero" => { "tags" => %w[gbadm_alpha] }, "layout" => "4" })
      post_auth creator_gallery_add_post_path(@gallery), @owner, params: { post_id: @cotag.id, band: "hero", format: :json }

      assert_response 404
      assert_empty(@gallery.creator_gallery_posts)
    end

    should "be the Owner's alone, answering an admin as an address with no gallery does" do
      get_auth edit_creator_gallery_path(@gallery), @admin
      assert_response 404

      post_auth creator_gallery_add_post_path(@gallery), @admin, params: { post_id: @own_g.id, band: "hero", format: :json }
      assert_response 404
      assert_empty(@gallery.creator_gallery_posts)
    end

    should "be logged once per session, where only admins read" do
      2.times do
        get_auth edit_creator_gallery_path(@gallery), @owner
        assert_response :success
      end

      logged = ModAction.where(category: "creator_gallery_build_as")
      assert_equal([@owner.id], logged.pluck(:creator_id))
      assert_match(/gbadm_alpha/, logged.sole.description)
      assert_includes(ModAction::ADMIN_ONLY_CATEGORIES, :creator_gallery_build_as)
    end

    # A held gallery has no Matrix ID: every page that names or reads one
    # still draws, and the page stays closed to everyone but staff.
    should "draw its page, its Identity dashboard and the claims list" do
      get_auth creator_gallery_path(@gallery), @owner
      assert_response :success

      get creator_gallery_path(@gallery)
      assert_response :success
      assert_select ".modcreator-contact", 0

      get_auth edit_creator_gallery_path(@gallery, view: "identity"), @owner
      assert_response :success

      get_auth admin_artist_claims_path, @owner
      assert_response :success
      assert_select "a", text: "held gallery gbadm_alpha"
    end
  end

  context "Asking for build-as on a gallery that is not held" do
    should "be refused, even for the Owner" do
      gallery = CreatorGallery.create!(slug: "maple", matrix_id: "@maple:41chan.net")

      get_auth edit_creator_gallery_path(gallery, build_as: "1"), @owner

      assert_response 403
      assert_match(/Build-as is for a held gallery only/, response.body)
    end
  end
end
