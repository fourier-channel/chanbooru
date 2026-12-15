# frozen_string_literal: true

require "test_helper"

# REPLACING A GALLERY WITH A HELD ONE (Horizon q-held-handover, answer (b);
# coordinator #2230, plan #2232, ruled #2235). A creator who already has a
# gallery redeems a claim code for a held one: after they confirm, the held
# gallery takes their gallery's place. What carries over is theirs and other
# people's (claims, the panel, groups, blog messages, Tuner channels, the
# canary record, the page's address); what goes is the replaced page's look,
# bands and view counters. Narrowest wins on who may see anything.
class CreatorGalleryHandoverTest < ActiveSupport::TestCase
  MXID = "@alpha:41chan.net"
  CORNER = { "title" => 5 }.freeze

  setup do
    @dir = Dir.mktmpdir("handover-prefixes")
    path = File.join(@dir, "creator_prefixes.yml")
    File.write(path, <<~YAML)
      editors: []
      prefixes:
        - {prefix: gccode_, provenance: Test, target_kind: site, target: example.org, scope: all, visible_to: admins}
        - {prefix: 41chan_, provenance: Matrix, target_kind: server, target: matrix.41chan.net, scope: all}
    YAML
    @was = ENV.fetch("FOURIER_CREATOR_PREFIXES", nil)
    ENV["FOURIER_CREATOR_PREFIXES"] = path
    CreatorPrefixes.reset!
    @spool = Dir.mktmpdir("creator-handover")
    FileUtils.mkdir(File.join(@spool, "receipts"))
    Danbooru.config.stubs(:creator_canary_spool).returns(@spool)
    @owner = create(:owner_user, name: "saber")
    @admin = create(:admin_user)
    @creator = create(:user, name: "alpha", matrix_id: MXID)
    @friend = create(:user, name: "friend")

    @old = CreatorGallery.create!(slug: "alpha", matrix_id: MXID, user: @creator, title: "Old title", default_audience: "groups",
                                  matrix_contact: "@alpha_contact:41chan.net", promoted_at: 2.days.ago)
    @old_claim = ArtistClaim.create!(artist: create(:artist, name: "gccode_alphaart"), creator_gallery: @old, by_review: true).tap { it.approve!(by: @admin) }
    @post = as(@owner) { create(:post, tag_string: "gccode_alphaart") }
    CreatorVisibility.forget!
    @group = CreatorGroup.create!(creator_gallery: @old, name: "41chan_alpha_friends")
    CreatorGroupMembership.create!(creator_group: @group, user: @friend, added_by: @creator, source: CreatorGroupMembership::SOURCES.first)
    @audience = CreatorPostAudience.create!(post: @post, creator_gallery: @old, audience: "private", updated_by: @creator)
    @rule = CreatorUserRule.create!(creator_gallery: @old, user: @friend, rule: CreatorUserRule::BLOCK, updated_by: @creator)
    @message = @old.creator_gallery_messages.create!(body: "my first post")
    @old_band = @old.creator_gallery_posts.create!(post: @post, band: "hero")
    @old_harmonics = %w[a b].map { |n| harmonic(@old, n) }
    @landing = LandingCategory.new(key: "promoted", label: "Promoted", kind: "galleries", creator_gallery: @old).tap { it.save!(validate: false) }

    @held = CreatorGallery.create!(slug: "gccode_alpha", held_since: Time.zone.now, page_private: true, title: "Held title")
    @held_claim = ArtistClaim.create!(artist: create(:artist, name: "gccode_alpha"), creator_gallery: @held, by_review: true).tap { it.approve!(by: @owner) }
    @held_band = @held.creator_gallery_posts.create!(post: @post, band: "hero")
    @held_harmonics = %w[c].map { |n| harmonic(@held, n) }
    @code = @held.issue_claim_code!(by: @owner)
  end

  teardown do
    ENV["FOURIER_CREATOR_PREFIXES"] = @was
    CreatorPrefixes.reset!
    FileUtils.rm_rf(@spool)
    FileUtils.rm_rf(@dir)
  end

  def harmonic(gallery, name)
    gallery.creator_gallery_harmonics.create!(site: "civitai", url: "https://civitai.com/user/#{name}", title: name, places: CreatorGalleryHarmonic::CONFIG["presets"].first.last)
  end

  def redeem(**opts)
    @held.redeem_claim_code!(@code, matrix_id: MXID, user: @creator, **opts)
  end

  context "The plan shown before confirming" do
    should "count what carries over and what goes, and keep the old address" do
      plan = @held.handover_plan(@old, user: @creator)

      assert_nil(plan.refusal)
      assert_equal("alpha", plan.address)
      assert_equal({ claims: 1, characters: 0, groups: 1, members: 1, post_audiences: 1, user_rules: 1, messages: 1, harmonics: 2 }, plan.carried)
      assert_equal({ bands: 1, title: "Old title" }, plan.replaced)
      assert_equal(3, plan.counting.size)
      assert_not(plan.over_cap?)
    end
  end

  context "Confirming" do
    should "put the held gallery in the old one's place, carrying the creator's things over" do
      assert_nil(redeem(replace: @old))

      assert_not(CreatorGallery.exists?(@old.id))
      @held.reload
      assert_equal(["alpha", MXID, @creator.id, nil], [@held.slug, @held.matrix_id, @held.user_id, @held.held_since])
      assert_nil(@held.claim_code_digest)
      assert_equal("Held title", @held.title)
      assert_equal([@held_claim.id, @old_claim.id].sort, @held.artist_claims.approved.pluck(:id).sort)
      assert_equal(@held.id, @group.reload.creator_gallery_id)
      assert_equal([@friend.id], @group.memberships.pluck(:user_id))
      assert_equal(@held.id, @audience.reload.creator_gallery_id)
      assert_equal(@held.id, @rule.reload.creator_gallery_id)
      assert_equal(@held.id, @message.reload.creator_gallery_id)
      assert_equal(@held.id, @landing.reload.creator_gallery_id)
      assert_equal(%w[c a b], @held.creator_gallery_harmonics.map(&:title))
      assert(@held.creator_gallery_harmonics.all?(&:shown))
      assert_equal([@held_band.id], @held.creator_gallery_posts.pluck(:id))
      assert_not(CreatorGalleryPost.exists?(@old_band.id))
      assert_equal("@alpha_contact:41chan.net", @held.contact)
      assert_not_nil(@held.promoted_at)
    end

    should "keep the narrowest of the two on who may see anything" do
      redeem(replace: @old)

      @held.reload
      assert_equal("groups", @held.default_audience)
      assert(@held.page_private)
    end

    should "take a narrower audience from the held gallery" do
      @held.update!(default_audience: "private")
      redeem(replace: @old)

      assert_equal("private", @held.reload.default_audience)
    end

    should "log it and tell the creator what carried over and what went" do
      redeem(replace: @old)

      logged = ModAction.where(category: "creator_gallery_claim").sole
      assert_match(/replacing their gallery alpha/, logged.description)
      told = CreatorCanaryAlert.find_by!(kind: "replaced")
      assert_equal(MXID, told.recipient)
      assert_match(/Carried over: .*1 group, 1 group member/, told.body)
      assert_match(/1 band/, told.body)
    end

    should "refuse without the confirmation, and change nothing" do
      refusal = redeem

      assert_match(/already has a gallery, alpha/, refusal)
      assert(@held.reload.held?)
      assert(CreatorGallery.exists?(@old.id))
    end

    should "refuse to replace a gallery that is not the account's own" do
      other = CreatorGallery.create!(slug: "beta", matrix_id: "@beta:41chan.net")
      refusal = redeem(replace: other)

      assert_match(/already has a gallery, alpha/, refusal)
      assert(CreatorGallery.exists?(other.id))
      assert(@held.reload.held?)
    end

    should "refuse when the held gallery has audience settings of its own" do
      CreatorUserRule.create!(creator_gallery: @held, user: @friend, rule: CreatorUserRule::ALLOW, updated_by: @owner)
      refusal = redeem(replace: @old)

      assert_match(/its own audience settings/, refusal)
      assert(@held.reload.held?)
      assert_equal(@old.id, @rule.reload.creator_gallery_id)
    end
  end

  context "Over the Tuner's cap" do
    setup do
      @old_harmonics += %w[d e f].map { |n| harmonic(@old, n) }
    end

    should "ask the creator to pick, dropping none silently" do
      plan = @held.handover_plan(@old, user: @creator)
      assert(plan.over_cap?)
      assert_equal(5, plan.cap)

      refusal = redeem(replace: @old)
      assert_match(/choose which 5/i, refusal)
      assert(@held.reload.held?)
    end

    should "keep the picked ones shown and the rest as hidden cards" do
      keep = (@held_harmonics + @old_harmonics).first(5).map(&:id)
      assert_nil(redeem(replace: @old, keep_harmonics: keep))

      @held.reload
      assert_equal(6, @held.creator_gallery_harmonics.size)
      assert_equal(keep.sort, @held.creator_gallery_harmonics.select(&:shown).map(&:id).sort)
    end

    should "refuse a pick over the cap" do
      keep = (@held_harmonics + @old_harmonics).map(&:id)
      assert_match(/choose which 5/i, redeem(replace: @old, keep_harmonics: keep))
    end
  end
end
