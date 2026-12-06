# frozen_string_literal: true

# THE WAVEBOARD STOCK LIBRARY (technetium docs/design/IMMERSIVE_CONTENT_POSTING.md
# sections 3-5; coordinator ruling, post #325 point 3). A stock item is a post
# carrying TAG; the library is a booru search (tags=stock). A stock item opens
# outside its rooms -- Gate 3 lets every viewer reach it, as a post placed on a
# public gallery is reached (MatrixViewerRooms.condition,
# Post#hidden_by_matrix_rooms?, MediaDoorAsk.closed_outside_rooms?) -- up to
# the reader's rank: every other gate still hides it from whoever may not see
# it, and a post whose every placement was redacted stays hidden.
#
# A post is submitted by tagging it SUBMITTED (StockSubmission records who
# and when), and voted on with the booru's own post votes. Only its vote
# approval adds TAG (Post#list_in_stock!, run by count! as the system user);
# staff take either tag off (Post#validate_stock_tag_change). Staff never
# list an item: approval is by the vote threshold (screening, not curation;
# design section 10).
#
# THE VOTE RULE (design row c, accepted by the Developer, post 296; meanings
# ruled on posts #446 and #452). count! lists a submitted post once THRESHOLD
# distinct eligible voters net of -1s have voted on it. A voter is eligible
# when:
#   - their linked Matrix id is in the Voice+ set (MatrixVoiceSet, Voice in a
#     side-panel room), and that set is fresh -- while it is missing or
#     stale nothing is counted, and the submission says why;
#   - their MATRIX account was registered before the submission (the set's
#     created times; a missing time is not eligible). Not the booru
#     account's age: a Matrix user's booru account is made on their first
#     booru visit, which may be the vote itself;
#   - their booru account is not jailed: not banned, not deleted, and no
#     pipeline role (TagBanishment.pipeline?: posting bots, the system user).
# An eligible vote is HELD, not counted, when it is one of at least
# BURST_SIZE votes on the post cast within BURST_VOTES_WITHIN of it by
# accounts whose Matrix registrations lie within BURST_JOINED_WITHIN of its
# voter's: a brigade's signature.
module WaveboardStock
  TAG = "stock"
  SUBMITTED = "stock_submitted"

  THRESHOLD = 10
  BURST_SIZE = 3
  BURST_VOTES_WITHIN = 10.minutes
  BURST_JOINED_WITHIN = 24.hours

  # Gate 3's row condition for a listed item, on the tag index's own
  # expression (index_posts_on_string_to_array_tag_string).
  CONDITION = "string_to_array(posts.tag_string, ' ') @> ARRAY['#{TAG}']".freeze

  module_function

  # @param post [Post] read from tag_string, so a post loaded without the
  #   column reads it rather than guess
  def listed?(post)
    tags = post.has_attribute?(:tag_string) ? post.tag_string : Post.unscoped.where(id: post.id).pick(:tag_string)
    tags.to_s.split.include?(TAG)
  end

  # Count a submitted post's votes, record the answer on its submission, and
  # list it when the threshold is met.
  #
  # @return [Hash, nil] the answer, or nil when the post is not submitted
  def count!(post)
    submission = StockSubmission.find_by(post_id: post.id)
    return nil if submission.nil? || !post.has_tag?(SUBMITTED)

    answer = tally(post, submission)
    submission.update!(last_count: answer, counted_at: Time.current)
    CurrentUser.scoped(User.system) { post.list_in_stock! } if answer[:approved]
    answer
  end

  # @return [Hash] { waiting: } while counting waits, else
  #   { net:, up:, down:, held:, ineligible:, threshold:, approved: }
  def tally(post, submission)
    return { waiting: "post ##{post.id} is deleted: a deleted post is never listed" } if post.is_deleted?

    reason = MatrixVoiceSet.wait_reason
    return { waiting: reason } if reason

    voice = MatrixVoiceSet.held
    joined = ->(vote) { voice.created_time(vote.user.matrix_id) }
    votes = PostVote.active.where(post_id: post.id).includes(:user).to_a
    eligible = votes.select { |vote| eligible?(vote.user, voice, submission) }
    held = eligible.select do |vote|
      eligible.count { |other| (other.created_at - vote.created_at).abs <= BURST_VOTES_WITHIN && (joined[other] - joined[vote]).abs <= BURST_JOINED_WITHIN } >= BURST_SIZE
    end
    counted = eligible - held
    net = counted.sum(&:score)

    {
      net: net, up: counted.count(&:is_positive?), down: counted.count(&:is_negative?), held: held.size,
      ineligible: votes.size - eligible.size, threshold: THRESHOLD, approved: net >= THRESHOLD,
    }
  end

  def eligible?(user, voice, submission)
    joined = voice.created_time(user.matrix_id)
    user.matrix_id.present? && voice.matrix_ids.include?(user.matrix_id) && joined.present? && joined < submission.created_at &&
      !user.is_banned? && !user.is_deleted? && !TagBanishment.pipeline?(user)
  end
end
