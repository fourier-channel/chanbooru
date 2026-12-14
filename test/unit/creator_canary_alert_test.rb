# frozen_string_literal: true

require "test_helper"

# THE CREATOR-DATA CANARY (coordinator #1785, approved #1800; the Developer,
# 2026-12-13: "I want actions to self-announce across surfaces"). Anything
# someone else does to a creator's own things is logged, and the log tells the
# creator in a Matrix message from Fourier-chan: what happened, who, when, and
# never any of the data itself. These tests write each event through its real
# write path and read what the booru hands the sender: the alert row, and the
# spool file the host unit sends from.
class CreatorCanaryAlertTest < ActiveSupport::TestCase
  AT = Time.utc(2026, 12, 13, 22, 40)

  setup do
    CreatorPrefixes.reset!
    @spool = Dir.mktmpdir("creator-canary")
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

  # What the host unit would find and send, oldest first.
  def spooled
    Dir.glob(File.join(@spool, "*.json")).map { |path| JSON.parse(File.read(path)) }
  end

  def receipt!(alert, **fields)
    File.write(File.join(@spool, "receipts", "#{alert.id}.json"), { id: alert.id, **fields }.to_json)
  end

  context "An admin opening a post its creator hid" do
    setup do
      CreatorPostAudience.set!(@post, gallery: @gallery, audience: "private", by: @maple)
      CreatorVisibility.forget!
    end

    should "tell the creator, in the approved words, and spool exactly that" do
      travel_to(AT) { CreatorVisibility.log_admin_view(@post, @admin) }

      alert = CreatorCanaryAlert.sole
      assert_equal("@maple:41chan.net", alert.recipient)
      assert_equal("pending", alert.state)
      assert_equal(@gallery, alert.creator_gallery)
      assert_equal(ModAction.find_by!(category: "creator_hidden_post_view"), alert.mod_action)
      assert_equal("An admin, rowan, opened your post ##{@post.id}, which you hid from them, at 22:40 UTC on 13 December. " \
                   "Admins may open a hidden post; each time one does, it is logged and I tell you.", alert.body)
      assert_equal([{ "id" => alert.id, "to" => "@maple:41chan.net", "body" => alert.body }], spooled)
    end

    should "tell only the gallery that hid it, not another that controls the post" do
      cedar = CreatorGallery.create!(matrix_id: "@cedar:41chan.net", slug: "cedar")
      CreatorControl.stubs(:controller_gallery_ids).returns({ @post.id => [@gallery.id, cedar.id] })

      CreatorVisibility.log_admin_view(@post, @admin)

      assert_equal(["@maple:41chan.net"], CreatorCanaryAlert.pluck(:recipient))
    end
  end

  # Approved in #1800, condition 3: FourierCreatorPrivacy answers no to an
  # admin, so a refusal hands out nothing and is not an event. Firing on it
  # would message the creator each time an admin loads any of their posts.
  should "not count a refusal of creator-only data as an event" do
    refused = FourierCreatorPrivacy.visible_to?(@post, @admin, nil)
    CreatorVisibility.log_admin_view(@post, @admin) # not hidden from them: nothing to log

    assert_not(refused)
    assert_equal(0, CreatorCanaryAlert.count)
    assert_empty(spooled)
  end

  should "send nothing for the creator's own acts" do
    @gallery.set_default_audience!("private", by: @maple)
    group = CreatorGroup.make!(@gallery, name: "41chan_maple_friends", by: @maple)
    group.add_member!(create(:user), by: @maple)
    CreatorUserRule.set!(@gallery, create(:user), rule: "block", by: @maple)

    assert_operator(ModAction.where(category: %w[creator_audience_update creator_group_create creator_group_member_add creator_user_rule_update]).count, :>=, 4)
    assert_equal(0, CreatorCanaryAlert.count)
    assert_empty(spooled)
  end

  # The membership webhook adds and removes as the system account, on the
  # creator's own automation: the creator's act, not someone else's.
  should "send nothing for the creator's own automation" do
    group = CreatorGroup.make!(@gallery, name: "41chan_maple_tier_1", tier: 1, by: @maple)
    group.add_member!(create(:user), by: User.system, source: CreatorGroupMembership::AUTOMATION)

    assert_equal(0, CreatorCanaryAlert.count)
  end

  should "tell the creator what an admin changed" do
    travel_to(AT) do
      @gallery.set_default_audience!("private", by: @admin)
      CreatorGroup.make!(@gallery, name: "41chan_maple_friends", by: @admin)
    end

    assert_equal(["An admin, rowan, changed your gallery at 22:40 UTC on 13 December: they set your default audience to Private.",
                  "An admin, rowan, changed your gallery at 22:40 UTC on 13 December: they made a group in it."],
                 CreatorCanaryAlert.order(:id).pluck(:body))
    assert_equal(CreatorCanaryAlert.order(:id).pluck(:body), spooled.pluck("body"))
  end

  should "name the post an admin changed the audience of" do
    travel_to(AT) { CreatorPostAudience.set!(@post, gallery: @gallery, audience: "private", by: @admin) }

    assert_equal("An admin, rowan, changed your gallery at 22:40 UTC on 13 December: they set the audience of your post ##{@post.id} to Private.",
                 CreatorCanaryAlert.sole.body)
  end

  context "A held gallery" do
    setup do
      @owner = create(:owner_user, name: "saber")
      @held = CreatorGallery.create!(slug: "cedar", held_since: Time.zone.now, page_private: true)
      ModAction.log("opened held gallery cedar to build it as its creator will see it", :creator_gallery_build_as, subject: @held, user: @owner)
      ModAction.log("changed the creator page held gallery cedar: saved its layout", :creator_gallery_change, subject: @held, user: @owner, canary: "saved its layout")
      ModAction.log("changed the creator page held gallery cedar: added post #1 to it", :creator_gallery_change, subject: @held, user: @owner, canary: "added post #1 to it")
    end

    should "send nothing while it is held, and log every event" do
      assert_equal(%w[held held held], CreatorCanaryAlert.where(creator_gallery: @held).pluck(:state))
      assert_equal([nil], CreatorCanaryAlert.distinct.pluck(:recipient))
      assert_empty(spooled)
    end

    should "send one summary when its creator claims it" do
      code = @held.issue_claim_code!(by: @owner)
      assert_nil(@held.redeem_claim_code!(code, matrix_id: "@cedar:41chan.net", user: create(:user, name: "cedar")))

      summary = CreatorCanaryAlert.find_by!(kind: "handover")
      assert_equal("@cedar:41chan.net", summary.recipient)
      assert_equal("Before you claimed your gallery, while it was held, admins opened it once to set it up and made 2 changes. " \
                   "Each is in the booru's log.", summary.body)
      assert_equal([summary.body], spooled.pluck("body"))
      assert_equal(%w[held held held], CreatorCanaryAlert.where.not(kind: "handover").pluck(:state))
    end
  end

  should "send the self-test the creator asked for" do
    alert = travel_to(AT) { CreatorCanaryAlert.self_test!(@gallery) }

    assert_equal("self_test", alert.kind)
    assert_equal("This is the test you asked for at 22:40 UTC on 13 December. If you can read it, alerts about your posts and gallery reach you.", alert.body)
    assert_equal([{ "id" => alert.id, "to" => "@maple:41chan.net", "body" => alert.body }], spooled)
  end

  context "Receipts" do
    setup do
      @alert = CreatorCanaryAlert.self_test!(@gallery)
    end

    should "mark an alert sent, keeping the event id, and remove the receipt" do
      receipt!(@alert, event_id: "$sent-event")
      CreatorCanaryAlert.collect_receipts

      @alert.reload
      assert_equal("sent", @alert.state)
      assert_equal("$sent-event", @alert.event_id)
      assert_not_nil(@alert.sent_at)
      assert_empty(Dir.children(File.join(@spool, "receipts")))
    end

    should "keep an alert the unit could not send unsent, with the reason" do
      receipt!(@alert, error: "the hub answered 502; it tries again")
      CreatorCanaryAlert.collect_receipts

      @alert.reload
      assert_equal("pending", @alert.state)
      assert_equal("the hub answered 502; it tries again", @alert.problem)
      assert_empty(Dir.children(File.join(@spool, "receipts")))
    end
  end

  # The lamp (#1800 condition 1): an alert not sent within 15 minutes is
  # counted, a held one never is.
  should "count the alerts left unsent past 15 minutes" do
    late = travel_to(16.minutes.ago) { CreatorCanaryAlert.self_test!(@gallery) }
    CreatorCanaryAlert.self_test!(@gallery)
    sent = travel_to(20.minutes.ago) { CreatorCanaryAlert.self_test!(@gallery) }
    sent.update!(state: "sent", event_id: "$e", sent_at: Time.zone.now)
    held = CreatorGallery.create!(slug: "cedar", held_since: Time.zone.now, page_private: true)
    travel_to(20.minutes.ago) { ModAction.log("opened held gallery cedar", :creator_gallery_build_as, subject: held, user: @admin) }

    assert_equal([late.id], CreatorCanaryAlert.unsent_late.ids)
  end

  # The lamp is read off the box without the database (#1979): the booru
  # writes its count into the spool every minute, and the sender, which cannot
  # reach the database, folds it into the status file the lamp reads.
  should "write the count of late alerts where the sender reads it, and nothing else" do
    late = travel_to(16.minutes.ago) { CreatorCanaryAlert.self_test!(@gallery) }
    File.delete(File.join(@spool, "#{late.id}.json"))
    CreatorCanaryAlert.write_count(now: AT)

    assert_equal({ "counted_at" => AT.to_i, "late_alerts" => 1 }, JSON.parse(File.read(File.join(@spool, "count.json"))))
    assert_equal(["count.json", "receipts"], Dir.children(@spool).sort, "written whole, then renamed into place")
  end

  should "log, not raise, when the count cannot be written" do
    Danbooru.config.stubs(:creator_canary_spool).returns(File.join(@spool, "missing"))
    Rails.logger.expects(:error).with(regexp_matches(/count not written/))

    assert_nothing_raised { CreatorCanaryAlert.write_count }
  end

  # Fail loudly, never drop: a spool the booru cannot write leaves the alert
  # unsent, saying why, and the admin's own act still goes through.
  should "keep the alert unsent, with the reason, when the spool cannot be written" do
    Danbooru.config.stubs(:creator_canary_spool).returns(File.join(@spool, "missing"))
    @gallery.set_default_audience!("private", by: @admin)

    alert = CreatorCanaryAlert.sole
    assert_equal("pending", alert.state)
    assert_match(/spool/, alert.problem)
    assert_equal("private", @gallery.reload.default_audience)
  end
end
