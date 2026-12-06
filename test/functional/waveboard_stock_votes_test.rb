# frozen_string_literal: true

require "test_helper"

# THE WAVEBOARD STOCK VOTE RULE (technetium docs/design/IMMERSIVE_CONTENT_POSTING.md
# section 5 and row c; coordinator rulings on posts #446 and #452). A post is
# submitted by tagging it `stock_submitted` (WaveboardStock::SUBMITTED), which
# records who and when (StockSubmission). It is listed in stock -- `stock`
# added, `stock_submitted` taken off, by the system user -- once THRESHOLD
# distinct eligible voters net of -1s have voted on it. A voter is eligible
# when their linked Matrix id is in the Voice+ set, their MATRIX account is
# older than the submission, and their booru account is not banned, not
# deleted and holds no pipeline role. Votes cast in a burst from accounts
# that joined together are held, not counted. While the Voice+ set is stale
# or missing, nothing is counted and the submission says why.
class WaveboardStockVotesTest < ActiveSupport::TestCase
  SUBMITTED_AT = Time.zone.parse("2026-12-06T12:00:00Z")

  def mxid(n) = "@voter#{n}:41chan.net"

  # Accounts whose Matrix accounts were registered days apart, so no two of
  # them joined together.
  def voters(range, joined: ->(n) { SUBMITTED_AT - 30.days - n.days })
    range.map do |n|
      @joined[mxid(n)] = joined.call(n)
      create(:user, matrix_id: mxid(n))
    end
  end

  def push_voice!(ids = @joined.keys, created: @joined, at: Time.current)
    MatrixVoiceSet.receive!({ at: (at.to_r * 1000).to_i, rooms: 26, matrix_ids: ids, created: created.transform_values { (it.to_r * 1000).to_i }})
  end

  # Votes spaced an hour apart, so none of them is a burst.
  def vote!(users, score: 1, spaced: 1.hour)
    users.each do |user|
      travel(spaced)
      create(:post_vote, post: @post, user: user, score: score)
    end
  end

  def count! = WaveboardStock.count!(@post.reload)

  setup do
    @joined = {}
    travel_to(SUBMITTED_AT)
    @uploader = create(:approver_user, name: "tunnel")
    @submitter = create(:user)
    @post = as(@uploader) { create(:post, tag_string: "waveboard_case", source: "mxc://41chan.net/clip", uploader: @uploader) }
    as(@submitter) { @post.update!(tag_string: "waveboard_case #{WaveboardStock::SUBMITTED}") }
  end

  context "a submission" do
    should "record who submitted it and when" do
      submission = StockSubmission.find_by!(post: @post)
      assert_equal(@submitter, submission.submitter)
      assert_equal(SUBMITTED_AT, submission.created_at)
    end

    should "not be withdrawn by a member, and be cleared when staff take it off" do
      assert_not(as(@submitter) { @post.reload.update(tag_string: "waveboard_case") })
      assert_match(/only staff take it off/, @post.errors.full_messages.join)

      as(create(:moderator_user)) { @post.reload.update!(tag_string: "waveboard_case") }
      assert_nil(StockSubmission.find_by(post: @post))
    end
  end

  context "the count" do
    should "list the post in stock at #{WaveboardStock::THRESHOLD} eligible voters, as the system user" do
      vote!(voters(1..WaveboardStock::THRESHOLD))
      push_voice!

      result = count!
      assert(result[:approved], result.inspect)
      assert(@post.reload.has_tag?(WaveboardStock::TAG))
      assert_not(@post.has_tag?(WaveboardStock::SUBMITTED))
      assert_equal(User.system, @post.versions.last.updater, "the approval is the system user's, visible as any edit is")
      assert(StockSubmission.exists?(post: @post), "the submission is kept: it names who submitted the item")
    end

    should "count net of -1s, and not list the post one vote short" do
      vote!(voters(1..WaveboardStock::THRESHOLD))
      vote!(voters(11..11), score: -1)
      push_voice!

      result = count!
      assert_equal(WaveboardStock::THRESHOLD - 1, result[:net])
      assert_not(result[:approved])
      assert_not(@post.reload.has_tag?(WaveboardStock::TAG))
    end

    should "count no vote from an ineligible voter" do
      vote!(voters(1..(WaveboardStock::THRESHOLD - 1)))
      outside = create(:user, matrix_id: "@nobody:41chan.net") # not in the Voice+ set
      young = voters(20..20, joined: ->(_) { SUBMITTED_AT + 1.minute }) # Matrix account newer than the submission
      banned = voters(22..22).each { create(:ban, user: it) }
      deleted = voters(23..23).each { it.update_columns(is_deleted: true) } # rubocop:disable Rails/SkipsModelValidations
      @uploader.update_columns(matrix_id: mxid(24)) # rubocop:disable Rails/SkipsModelValidations -- a posting bot (a creator-prefix editor) with Voice
      @joined[mxid(24)] = SUBMITTED_AT - 90.days
      unlinked = create(:user)
      vote!([outside, *young, *banned, *deleted, @uploader, unlinked])
      push_voice!

      result = count!
      assert_equal(WaveboardStock::THRESHOLD - 1, result[:net], result.inspect)
      assert_equal(6, result[:ineligible])
      assert_not(@post.reload.has_tag?(WaveboardStock::TAG))
    end

    should "count nobody while the Voice+ set carries no registration times" do
      vote!(voters(1..WaveboardStock::THRESHOLD))
      push_voice!(created: {})

      result = count!
      assert_equal(0, result[:net], result.inspect)
      assert_equal(WaveboardStock::THRESHOLD, result[:ineligible])
    end

    should "hold a burst of votes from accounts that joined together, and count the same votes spread out" do
      vote!(voters(1..(WaveboardStock::THRESHOLD - 3)))
      together = voters(30..32, joined: ->(n) { SUBMITTED_AT - 10.days + n.minutes })
      vote!(together, spaced: 1.minute)
      push_voice!

      result = count!
      assert_equal(3, result[:held], result.inspect)
      assert_equal(WaveboardStock::THRESHOLD - 3, result[:net])
      assert_not(@post.reload.has_tag?(WaveboardStock::TAG))

      PostVote.where(user: together).find_each { it.update_columns(created_at: it.created_at + ((it.user_id - together.first.id) * 1.hour)) } # rubocop:disable Rails/SkipsModelValidations
      result = count!
      assert_equal(0, result[:held], result.inspect)
      assert(result[:approved])
    end

    should "wait, and say why, while the Voice+ set is missing or stale" do
      vote!(voters(1..WaveboardStock::THRESHOLD))
      assert_match(/no Voice\+ set has been pushed/, count![:waiting])

      push_voice!(at: 1.hour.ago)
      result = count!
      assert_match(/Voice\+ set is \d+ min old/, result[:waiting])
      assert_not(@post.reload.has_tag?(WaveboardStock::TAG))
      assert_equal(result[:waiting], StockSubmission.find_by!(post: @post).last_count["waiting"])
    end
  end

  context "what starts a count" do
    should "be a vote on a submitted post, and a newer Voice+ set" do
      user = voters(1..1).first
      assert_enqueued_with(job: WaveboardStockCountJob, args: [@post.id]) { create(:post_vote, post: @post, user: user, score: 1) }
      assert_enqueued_with(job: WaveboardStockCountJob, args: []) { push_voice! }
      assert_no_enqueued_jobs(only: WaveboardStockCountJob) { push_voice!(at: 1.day.ago) }
    end
  end
end
