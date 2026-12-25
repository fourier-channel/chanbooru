# frozen_string_literal: true

require "test_helper"

# A MATRIX IMAGE FOLLOWS ITS POST, IN ITS ROOMS TOO (operator, 2026-11-11):
# "a sensitive image showing up for a moment and then visibly popping out of
# existence". fourier-auth asks, for a room member, which posts holding the
# image the booru hides from them (MediaDoorAsk.hidden_from_reader) and
# refuses the image when one is hidden; Technetium pops the message.
class MediaDoorMatrixReaderTest < ActionDispatch::IntegrationTest
  setup do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    Danbooru.config.stubs(:anonymous_default_deny?).returns(true)
    Danbooru.config.stubs(:gate3_matrix_posts_enforced?).returns(true)
    Danbooru.config.stubs(:deleted_post_visibility_level).returns(User::Levels::ADMIN) # production's; the test env shows them to all
    Danbooru.config.stubs(:fourier_media_door).returns("fourier-auth")
    Resolv.stubs(:getaddresses).with("fourier-auth").returns(["127.0.0.1"])
    MediaDoorAsk.instance_variable_set(:@door_addresses, nil) # its lookup is kept between requests

    @tunnel = create(:contributor_user)
    @member = create(:user, matrix_id: "@member:41chan.net")
    # A reader past gate 1: the account flag, not the level.
    @gold = create(:gold_user, sees_restricted_posts: true, matrix_id: "@gold:41chan.net")
    @plain, @gated, @deleted = as(@tunnel) do
      [
        create(:post, uploader: @tunnel, md5: SecureRandom.hex(16), tag_string: "rain"),
        create(:post, uploader: @tunnel, md5: SecureRandom.hex(16), tag_string: "rain child"),
        create(:post, uploader: @tunnel, md5: SecureRandom.hex(16), tag_string: "rain"),
      ]
    end
    # Rooms the readers are not in: the rooms are not this ask's question.
    [@plain, @gated, @deleted].each { |post| post.update_columns(room_ids: ["!elsewhere:41chan.net"]) } # rubocop:disable Rails/SkipsModelValidations -- PostMxc's answer
    @deleted.update_columns(is_deleted: true) # rubocop:disable Rails/SkipsModelValidations -- the state, not how it is reached
  end

  # Each md5 asked about outside its rooms, and whether it is hidden there.
  def outside(rows)
    rows.to_h { |row| [row["md5"], row["hidden_outside_rooms"]] }
  end

  def every_md5
    [@placed, @placed_gated, @placed_deleted, @loose, @redacted, @booru].map(&:md5)
  end

  def ask(md5s, matrix_id:, media_door: "matrix_reader")
    get posts_path(format: :json), params: { tags: "md5:#{md5s.join(",")}", only: "is_deleted,md5,source", limit: md5s.size, media_door: media_door, matrix_id: matrix_id }
    assert_response :success, response.body.first(400)
    response.parsed_body
  end

  def hidden(rows)
    rows.to_h { |row| [row["md5"], row["hidden"]] }
  end

  def all_md5s
    [@plain, @gated, @deleted].map(&:md5)
  end

  should "hide a gated or deleted post from a member, whatever the rooms" do
    assert_equal({ @plain.md5 => false, @gated.md5 => true, @deleted.md5 => true }, hidden(ask(all_md5s, matrix_id: "@member:41chan.net")))
  end

  should "not hide a gated post from a flagged reader" do
    assert_equal({ @plain.md5 => false, @gated.md5 => false, @deleted.md5 => true }, hidden(ask(all_md5s, matrix_id: "@gold:41chan.net")))
  end

  should "read the Matrix id case-blind, as the account was linked" do
    assert_equal({ @gated.md5 => false }, hidden(ask([@gated.md5], matrix_id: "@Gold:41chan.net")))
  end

  should "answer a reader with no booru account as a stranger, and make none" do
    assert_no_difference("User.count") do
      assert_equal({ @plain.md5 => false, @gated.md5 => true, @deleted.md5 => true }, hidden(ask(all_md5s, matrix_id: "@nobody:41chan.net")))
    end
    assert_nil(session[:user_id], "the ask signed someone in")
  end

  should "answer a reader whose account was deleted no more openly than a stranger" do
    @gold.update_columns(is_deleted: true) # rubocop:disable Rails/SkipsModelValidations -- the state, not how it is reached
    assert_equal({ @gated.md5 => true }, hidden(ask([@gated.md5], matrix_id: "@gold:41chan.net")))
  end

  # A DELETED ACCOUNT KEEPS WHAT WAS HELD ON IT. Its owner may bring it back by
  # signing in to Matrix again, with its level and the creators' blocks, so
  # until then the door answers it as a stranger AND as that row: whatever
  # either is refused, it is refused.
  context "for a reader whose account was deleted" do
    setup do
      creator = create(:user)
      @gallery = CreatorGallery.create!(matrix_id: "@maple:41chan.net", slug: "maple-cv", user: creator)
      @maple = as(@tunnel) { as_the_jail { create(:post, uploader: @tunnel, tag_string: "rain", rating: "g", md5: SecureRandom.hex(16)) } }
      FourierPostCreator.create!(post: @maple, mxid: "@maple:41chan.net", recorded_by: @tunnel.id)
      @blocked = create(:user, matrix_id: "@blocked:41chan.net")
      CreatorUserRule.set!(@gallery, @blocked, rule: CreatorUserRule::BLOCK, by: creator)
      @blocked.update_columns(is_deleted: true) # rubocop:disable Rails/SkipsModelValidations -- the state, not how it is reached
      CreatorVisibility.forget!
    end

    teardown do
      CreatorPrefixes.reset!
    end

    should "still be refused a post its creator blocked it from" do
      assert_equal({ @maple.md5 => false }, hidden(ask([@maple.md5], matrix_id: "@nobody:41chan.net")), "the control: a stranger is shown it")
      assert_equal({ @maple.md5 => true }, hidden(ask([@maple.md5], matrix_id: "@blocked:41chan.net")))
    end
  end

  should "leave out an md5 no post holds, so the rooms alone decide it" do
    assert_equal({ @plain.md5 => false }, hidden(ask([@plain.md5, SecureRandom.hex(16)], matrix_id: "@member:41chan.net")))
  end

  should "not be honoured from a peer that is not the media door" do
    Resolv.stubs(:getaddresses).with("fourier-auth").returns(["10.9.9.9"])
    rows = ask(all_md5s, matrix_id: "@gold:41chan.net")
    assert(rows.none? { |row| row.key?("hidden") }, "a peer that is not the door was answered the in-room ask: #{rows.inspect}")
  end

  should "not be honoured for a matrix_id that is not one" do
    rows = ask(all_md5s, matrix_id: "gold")
    assert(rows.none? { |row| row.key?("hidden") }, "an ask with no Matrix id was answered the in-room ask: #{rows.inspect}")
  end

  # OUTSIDE ITS ROOMS, A PLACED POST IS THE BOORU'S TO DECIDE (operator,
  # 2026-11-11: "we let the booru surface, as the more permissive of the two
  # surfaces due to the explicit creator grant, decide"). For a reader the
  # rooms refused, fourier-auth reads hidden_outside_rooms: every gate,
  # Gate 3 included, as it stands for a reader in none of the post's rooms --
  # so it passes only a post that is not a Matrix post, or one placed on a
  # public gallery (MembersOnly.placed_ids) with rooms left, and then only
  # what the reader's own rank may see.
  context "for a reader outside the post's rooms" do
    setup do
      room = MatrixRoom.intern!(["!art:41chan.net"]).fetch("!art:41chan.net")
      @placed, @placed_gated, @placed_deleted, @loose, @redacted, @booru = as(@tunnel) do
        Array.new(6) { |i| create(:post, uploader: @tunnel, md5: SecureRandom.hex(16), tag_string: (i == 1) ? "night child" : "night") }
      end
      [@placed, @placed_gated, @placed_deleted, @loose].each { |post| post.update_columns(room_ids: [room]) } # rubocop:disable Rails/SkipsModelValidations -- PostMxc's answer
      @redacted.update_columns(room_ids: []) # rubocop:disable Rails/SkipsModelValidations -- every placement redacted
      @booru.update_columns(room_ids: [MatrixViewerRooms::NOT_MATRIX]) # rubocop:disable Rails/SkipsModelValidations -- not a Matrix post
      @placed_deleted.update_columns(is_deleted: true) # rubocop:disable Rails/SkipsModelValidations -- the state, not how it is reached
      MembersOnly.remember_placed([@placed, @placed_gated, @placed_deleted, @redacted].map(&:id))
    end

    should "pass a placed post, and a post not from Matrix, as far as a member's rank goes" do
      assert_equal({ @placed.md5 => false, @placed_gated.md5 => true, @placed_deleted.md5 => true, @loose.md5 => true, @redacted.md5 => true, @booru.md5 => false },
                   outside(ask(every_md5, matrix_id: "@member:41chan.net")))
    end

    should "pass a placed post behind a sensitive tag to a flagged reader" do
      assert_equal({ @placed.md5 => false, @placed_gated.md5 => false, @placed_deleted.md5 => true, @loose.md5 => true, @redacted.md5 => true, @booru.md5 => false },
                   outside(ask(every_md5, matrix_id: "@gold:41chan.net")))
    end

    should "pass nothing once the placement has lapsed" do
      travel(3.hours) do
        assert_equal({ @placed.md5 => true, @placed_gated.md5 => true }, outside(ask([@placed, @placed_gated].map(&:md5), matrix_id: "@gold:41chan.net")))
      end
    end
  end

  # SAFE MODE OUTSIDE THE ROOMS. A reader the booru keeps in safe mode (their
  # own setting, the age-check lock, Restricted, or no booru account) is
  # refused outside the post's rooms what their booru page would not show
  # them: ratings q and e, and a post with a safe-mode tag. Inside a member's
  # own rooms the room is the gate (CONTENT_GATING.md), so `hidden` is not
  # touched by safe mode.
  context "for a reader in safe mode" do
    setup do
      Danbooru.config.stubs(:safe_mode_restricted_tags).returns(["swimsuit"])
      @nsfw, @general, @tagged = as(@tunnel) do
        [
          create(:post, uploader: @tunnel, md5: SecureRandom.hex(16), tag_string: "dusk", rating: "e"),
          create(:post, uploader: @tunnel, md5: SecureRandom.hex(16), tag_string: "dusk", rating: "g"),
          create(:post, uploader: @tunnel, md5: SecureRandom.hex(16), tag_string: "dusk swimsuit", rating: "g"),
        ]
      end
      [@nsfw, @general, @tagged].each { |post| post.update_columns(room_ids: [MatrixViewerRooms::NOT_MATRIX]) } # rubocop:disable Rails/SkipsModelValidations -- not a Matrix post
      @md5s = [@nsfw, @general, @tagged].map(&:md5)
      @safe_outside = { @nsfw.md5 => true, @general.md5 => false, @tagged.md5 => true }
    end

    should "refuse q, e and safe-mode tags outside the rooms to an age-check-locked member" do
      @member.update_columns(age_check_pending: true) # rubocop:disable Rails/SkipsModelValidations -- the state, not how it is reached
      assert_equal(@safe_outside, outside(ask(@md5s, matrix_id: "@member:41chan.net")))
    end

    should "refuse them to a member who turned safe mode on" do
      @member.update!(enable_safe_mode: true)
      assert_equal(@safe_outside, outside(ask(@md5s, matrix_id: "@member:41chan.net")))
    end

    should "refuse them to a Restricted reader" do
      create(:restricted_user, matrix_id: "@held:41chan.net")
      assert_equal(@safe_outside, outside(ask(@md5s, matrix_id: "@held:41chan.net")))
    end

    should "refuse them to a Restricted reader whose account was deleted" do
      create(:restricted_user, matrix_id: "@held:41chan.net").update_columns(is_deleted: true) # rubocop:disable Rails/SkipsModelValidations -- the state, not how it is reached
      assert_equal(@safe_outside, outside(ask(@md5s, matrix_id: "@held:41chan.net")))
    end

    should "refuse them to a reader with no booru account" do
      assert_equal(@safe_outside, outside(ask(@md5s, matrix_id: "@nobody:41chan.net")))
    end

    should "pass them to a member not in safe mode" do
      assert_equal({ @nsfw.md5 => false, @general.md5 => false, @tagged.md5 => false }, outside(ask(@md5s, matrix_id: "@member:41chan.net")))
    end

    should "leave the in-room answer to the rooms" do
      @member.update_columns(age_check_pending: true) # rubocop:disable Rails/SkipsModelValidations -- the state, not how it is reached
      assert_equal({ @nsfw.md5 => false, @general.md5 => false, @tagged.md5 => false }, hidden(ask(@md5s, matrix_id: "@member:41chan.net")))
    end
  end

  should "refuse an ask that is not about md5s" do
    Danbooru.config.stubs(:anonymous_default_deny?).returns(false) # past the members-only gate, which refuses it first
    get posts_path(format: :json), params: { tags: "rain", media_door: "matrix_reader", matrix_id: "@gold:41chan.net" }
    assert_response 400
  end
end
