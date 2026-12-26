# frozen_string_literal: true

require "test_helper"
require "open3"

# The two halves of the creator canary agree on every text. The booru writes
# each alert (CreatorCanaryAlert and the writers that hand it a phrase); the
# host unit (script/creator-canary/send.mjs) sends only the texts it carries
# and refuses anything holding a link, an address or a domain name. An alert
# the sender refuses never reaches the owner, so a name nobody checked -- an
# admin's, a gallery address, a group's -- must never switch an alert off.
#
# These tests write every kind of body through the booru's own writers and
# ask the sender's own check about each one, under node. Change either side
# alone and they fail.
class CreatorCanaryBodiesTest < ActiveSupport::TestCase
  AT = Time.utc(2026, 12, 13, 22, 40)
  SENDER = Rails.root.join("script/creator-canary/send.mjs")
  # Bodies in on stdin as a JSON array; out, for each, the sender's refusal
  # or null.
  CHECK = <<~JS
    import { bodyRefusal, PROFILES } from #{"file://#{SENDER}".to_json};
    let input = "";
    for await (const chunk of process.stdin) input += chunk;
    console.log(JSON.stringify(JSON.parse(input).map((body) => bodyRefusal(body, PROFILES.canary.shapes))));
  JS

  setup do
    CreatorPrefixes.reset!
    @spool = Dir.mktmpdir("creator-canary-bodies")
    FileUtils.mkdir(File.join(@spool, "receipts"))
    Danbooru.config.stubs(:creator_canary_spool).returns(@spool)
    @tunnel = create(:builder_user, name: "tunnel")
    @admin = create(:admin_user, name: "rowan")
    @maple = create(:user, name: "maple", matrix_id: "@maple:41chan.net")
    @gallery = CreatorGallery.create!(matrix_id: "@maple:41chan.net", slug: "maple", user: @maple)
    @post = as(@tunnel) { create(:post, uploader: @tunnel, tag_string: "landscape") }
    FourierPostCreator.create!(post: @post, mxid: "@maple:41chan.net", recorded_by: @tunnel.id)
    CreatorVisibility.forget!
  end

  teardown do
    FileUtils.rm_rf(@spool)
  end

  # The sender's refusal of each body, from send.mjs itself.
  def refusals(bodies)
    out, err, status = Open3.capture3("node", "--input-type=module", "-e", CHECK, stdin_data: bodies.to_json)
    assert(status.success?, "node could not run the sender's check (exit #{status.exitstatus}): #{err}")
    JSON.parse(out)
  end

  def assert_sendable(bodies)
    refused = bodies.zip(refusals(bodies)).select { |_, why| why }
    assert_empty(refused.map { |body, why| "#{why}: #{body}" }, "the sender would refuse these alerts, so their owners would never hear of them")
  end

  def body_for(category, actor, canary: nil)
    CreatorCanaryAlert.send(:body_for, ModAction.new(category: category, created_at: AT, subject_id: @post.id, canary: canary), actor)
  end

  # Every "they ..." phrase the gallery controller logs a change with, read
  # from its source so a new or reworded one is checked too.
  def controller_phrases
    source = Rails.root.join("app/controllers/creator_galleries_controller.rb").read
    literals = source.lines.grep(/log_change\(/).flat_map { it.scan(/"((?:[^"\\]|\\.)*)"/).flatten }
    phrases = literals.map { it.gsub(/#\{[^}]*\}/, "12345") }.select { it.strip.include?(" ") }
    fields = CreatorGalleriesController::PAGE_FIELD_WORDS.values
    ["changed #{fields.to_sentence}", "changed #{fields.to_sentence} and made it private", "opened it to everyone", *phrases]
  end

  def plan(address:, each: 0, bands: 0)
    carried = %i[claims characters groups members post_audiences user_rules messages harmonics].index_with(each)
    CreatorGallery::HandoverPlan.new(address: address, carried: carried, replaced: { bands: bands, title: "t" }, counting: [], cap: 8)
  end

  def group!(gallery, name, tier: nil)
    CreatorGroup.make!(gallery, name: name, by: @admin, tier: tier)
  end

  # Sabotage control: the check runs, and it refuses what the sender refuses.
  should "refuse a body the sender does not carry, so a pass below means the check ran" do
    bad = ["An admin, rowan.dev, changed your gallery at 22:40 UTC on 13 December: they made a group in it.",
           "An admin changed your gallery at 22:40 UTC on 13 December: they #{"x" * 601}.",
           "hello"]

    assert_equal(["its body carries a link, an address or a domain name", "its body is not one of the texts this sender carries",
                  "its body is not one of the texts this sender carries"], refusals(bad))
  end

  should "write every act's alert so the sender sends it, whatever the admin is called" do
    actors = [@admin, build(:admin_user, name: "rowan.dev"), build(:admin_user, name: "www.rowan"), build(:admin_user, name: "r" * 65)]
    bodies = actors.flat_map do |actor|
      CreatorCanaryAlert::CATEGORIES.flat_map do |category|
        if category == "creator_gallery_change"
          controller_phrases.map { body_for(category, actor, canary: it) }
        else
          [body_for(category, actor)]
        end
      end
    end

    assert_operator(controller_phrases.size, :>=, 9, "the controller's log_change phrases were not found; this test reads them from its source")
    assert_sendable(bodies)
  end

  should "leave out an admin's name the sender would refuse, and still tell the owner" do
    dotted = build(:admin_user, name: "rowan.dev")

    assert_equal("An admin changed your gallery at 22:40 UTC on 13 December: they made a group in it.", body_for("creator_group_create", dotted))
    assert_equal("An admin opened your post ##{@post.id}, which you hid from them, at 22:40 UTC on 13 December. " \
                 "Admins may open a hidden post; each time one does, it is logged and I tell you.", body_for("creator_hidden_post_view", dotted))
    assert_equal("An admin, rowan, opened your gallery's editor at 22:40 UTC on 13 December. Nothing was changed by opening it; I'll tell you if anything is.",
                 body_for("creator_gallery_editor_open", @admin))
    %W[row\u200ean row\u200fan row\u2066an row\u2069an row\u202ean row\u0007an].each do |name|
      assert_equal("An admin changed your gallery at 22:40 UTC on 13 December: they made a group in it.",
                   body_for("creator_group_create", build(:admin_user, name: name)), name.dump)
    end
    assert_equal(["maple_a", "3 more"], CreatorCanaryAlert.group_names(%W[maple_a maple\u200eb maple\u2067c maple\u0007d]))
  end

  should "write audience alerts the sender sends, however many groups and whatever they are called" do
    long = ("a".."h").map { |letter| group!(@gallery, "41chan_maple_#{letter}_#{"x" * 84}") }
    tier = group!(@gallery, "41chan_maple_tier_1", tier: 1)
    ids = long.map(&:id)
    oak = CreatorGallery.create!(matrix_id: "@www.oak:41chan.net", slug: "www.oak")
    oaks = group!(oak, "41chan_www.oak_friends")
    before = CreatorCanaryAlert.maximum(:id)

    travel_to(AT) do
      @gallery.set_default_audience!("groups", by: @admin, group_ids: ids)
      @gallery.set_default_audience!("public", by: @admin, group_ids: [*ids, tier.id])
      @gallery.set_default_audience!("private", by: @admin)
      @gallery.set_default_audience!("groups", by: @admin, group_ids: [tier.id])
      CreatorPostAudience.set!(@post, gallery: @gallery, audience: "groups", by: @admin, group_ids: ids)
      CreatorPostAudience.set!(@post, gallery: @gallery, audience: "inherit", by: @admin)
      oak.set_default_audience!("groups", by: @admin, group_ids: [oaks.id])
    end
    bodies = CreatorCanaryAlert.where(id: (before + 1)..).order(:id).pluck(:body)

    assert_equal(7, bodies.size)
    assert_sendable(bodies)
    names = long.first(3).map(&:name)
    assert_equal("An admin, rowan, changed your gallery at 22:40 UTC on 13 December: they set your default audience to Members of #{names.join(", ")}, and 5 more.", bodies[0])
    assert_equal("An admin, rowan, changed your gallery at 22:40 UTC on 13 December: they set your default audience to Members of 1 group.", bodies[6])
  end

  should "write the self test, handover and replacement alerts so the sender sends them" do
    bodies = travel_to(AT) do
      [CreatorCanaryAlert.self_test!(@gallery).body,
       *[[1, 1], [3, 0], [0, 2]].map do |opened, changed|
         CreatorCanaryAlert.where(creator_gallery: @gallery, state: "held").find_each { it.update!(state: "sent") }
         opened.times { CreatorCanaryAlert.create!(creator_gallery: @gallery, kind: "opened", state: "held", body: "opened") }
         changed.times { CreatorCanaryAlert.create!(creator_gallery: @gallery, kind: "changed", state: "held", body: "changed") }
         CreatorCanaryAlert.handover!(@gallery).body
       end,
       *[plan(address: "maple"), plan(address: "maple", each: 1, bands: 1), plan(address: "maple/art=2", each: 2, bands: 3),
         plan(address: "maple.art", each: 1), plan(address: "www.maple", each: 2, bands: 2)].map { CreatorCanaryAlert.replaced!(@gallery, it).body }]
    end

    assert_sendable(bodies)
    assert_equal("You replaced your gallery with the one held for you; it keeps your gallery's address. Carried over: nothing else, and the address maple. " \
                 "Gone with the old page: its look and title and its view counts.", bodies[4])
    assert_match(/, and its address\. Gone with the old page/, bodies[7])
  end
end
