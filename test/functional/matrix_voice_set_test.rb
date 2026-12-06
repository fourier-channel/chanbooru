# frozen_string_literal: true

require "test_helper"

# THE VOICE+ SET (Waveboard stock votes; desk-fourier-auth #427, agreed #429):
# fourier-auth's account pushes the whole set of local Matrix ids that hold
# Voice (power level 25 or more) in a side-panel room, as
#
#   POST /fourier_jail/release.json {"voice": {"at": <ms>, "rooms": <n>, "matrix_ids": [...]}}
#
# and the booru keeps it whole, newer `at` winning, answering
# {"voice": {"at": <held at>, "count": <held ids>}}. A held set older than
# MatrixVoiceSet::STALE_AFTER is no set: vote counting waits and says why.
class MatrixVoiceSetTest < ActionDispatch::IntegrationTest
  AT = 1_792_026_850_598

  def push(voice, caller = @gate)
    post_auth fourier_jail_release_path(format: :json), caller, params: { voice: voice }, as: :json
    response.parsed_body
  end

  def set(at: AT, rooms: 26, ids: ["@b:41chan.net", "@a:41chan.net"]) = { at: at, rooms: rooms, matrix_ids: ids }

  setup do
    @gate = create(:gold_user, name: "gate")
    travel_to(Time.zone.at(AT / 1000.0) + 1.minute)
  end

  context "a push from fourier-auth's account" do
    should "be held whole, sorted and deduplicated, and answered with what is held" do
      body = push(set(ids: ["@b:41chan.net", "@a:41chan.net", "@b:41chan.net"]))

      assert_response :success
      assert_equal({ "voice" => { "at" => AT, "count" => 2 }}, body)
      assert_equal(%w[@a:41chan.net @b:41chan.net], MatrixVoiceSet.held.matrix_ids)
      assert_equal(26, MatrixVoiceSet.held.rooms)
      assert_nil(MatrixVoiceSet.held.created_time("@a:41chan.net"), "no created map: no registration time, so nobody is eligible")

      push(set(at: AT + 1).merge(created: { "@a:41chan.net" => 86_400_000, "@b:41chan.net" => 172_800_000 }))
      assert_response :success
      assert_equal(Time.zone.at(86_400), MatrixVoiceSet.held.created_time("@a:41chan.net"))
    end

    should "replace the held set only when newer, so a person who loses Voice drops out" do
      push(set)
      body = push(set(at: AT - 1, ids: ["@c:41chan.net"]))
      assert_equal({ "at" => AT, "count" => 2 }, body["voice"], "an older push never replaces the held set")
      push(set(at: AT, ids: ["@c:41chan.net"]))
      assert_equal(%w[@a:41chan.net @b:41chan.net], MatrixVoiceSet.held.matrix_ids, "an equal at is not newer")

      body = push(set(at: AT + 1, ids: ["@a:41chan.net"]))
      assert_equal({ "at" => AT + 1, "count" => 1 }, body["voice"])
      assert_equal(%w[@a:41chan.net], MatrixVoiceSet.held.matrix_ids)

      push(set(at: AT + 2, ids: []))
      assert_equal([], MatrixVoiceSet.held.matrix_ids, "an empty set is a real answer: nobody holds Voice")
    end

    should "refuse a malformed set with 422 naming what to send, and keep what is held" do
      push(set)
      [
        [{ rooms: 1, matrix_ids: [] }, /at/],
        [set(at: "soon"), /at/],
        [set(rooms: -1), /rooms/],
        [set(ids: "@a:41chan.net"), /matrix_ids/],
        [set(ids: ["a:41chan.net"]), /matrix_ids/],
        [set(ids: ["@a b:41chan.net"]), /matrix_ids/],
        [set(at: AT + 10.minutes.in_milliseconds), /ahead of the booru's clock/],
        [set.merge(created: { "@a:41chan.net" => AT }), /names 1 of the 2 matrix_ids/],
        [set.merge(created: { "@a:41chan.net" => AT, "@b:41chan.net" => "yesterday" }), /voice.created must map/],
        [set.merge(created: { "@a:41chan.net" => AT, "@b:41chan.net" => AT, "@z:41chan.net" => AT }), /voice.created must map/],
        [set.merge(created: [AT]), /voice.created must map/],
        ["all", /object/],
      ].each do |voice, message|
        body = push(voice)
        assert_response 422, voice.inspect
        assert_match(message, body["error"], voice.inspect)
      end
      assert_equal(AT, MatrixVoiceSet.held.at_ms)
    end

    should "refuse a body carrying both voice and placements: each is a request of its own" do
      post_auth fourier_jail_release_path(format: :json), @gate, params: { voice: set, placements: { stream: "live" }}, as: :json
      assert_response 422
      assert_match(/one request each/, response.parsed_body["error"])
      assert_nil(MatrixVoiceSet.held)
    end
  end

  context "a push from any other account" do
    should "be refused, the posting bots and members included" do
      [create(:user), create(:approver_user, name: "tunnel"), create(:admin_user)].each do |caller|
        push(set, caller)
        assert_response 403, caller.name
      end
      assert_nil(MatrixVoiceSet.held)
    end
  end

  context "the held set's standing" do
    should "say why counting waits when no set was pushed, and when the held one is stale" do
      assert_match(/no Voice\+ set has been pushed/, MatrixVoiceSet.wait_reason)
      assert_nil(MatrixVoiceSet.voice_ids)

      push(set)
      assert_nil(MatrixVoiceSet.wait_reason)
      assert_equal(Set["@a:41chan.net", "@b:41chan.net"], MatrixVoiceSet.voice_ids)

      travel(MatrixVoiceSet::STALE_AFTER - 1.minute)
      assert_nil(MatrixVoiceSet.wait_reason, "29 min old still stands")

      travel(1.minute + 30.seconds) # travel_to drops the push's 0.598 s, so the set is about 31.5 min old
      assert_match(/the Voice\+ set is 31 min old/, MatrixVoiceSet.wait_reason)
      assert_nil(MatrixVoiceSet.voice_ids, "a stale set is no set: it counts nobody and everybody alike")
    end
  end
end
