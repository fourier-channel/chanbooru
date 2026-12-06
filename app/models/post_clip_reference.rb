# frozen_string_literal: true

# A Waveboard clip's reference to the work it was sliced from (coordinator
# rulings, posts #325 and #330): the provider, the video's id there, and the
# slice begin and end in milliseconds. The clip's post keeps its mxc as its
# source (Post#validate_clip_source), because a source that is not an mxc
# makes the media gate release the file outside its rooms; this record holds
# what the source would otherwise have said. Nothing that releases media
# reads it, and the booru never fetches the video.
#
# Written once, with the post (POST /posts.json, post[clip]); the database's
# check constraints say the same as the validations below.
class PostClipReference < ApplicationRecord
  # The providers a clip may come from, and the shape of a video id there.
  VIDEO_IDS = {
    "youtube" => /\A[A-Za-z0-9_-]{11}\z/,
  }.freeze

  belongs_to :post

  validates :provider, inclusion: { in: VIDEO_IDS.keys, message: "must be one of: #{VIDEO_IDS.keys.join(", ")}" }
  validates :video_id, format: { with: ->(ref) { VIDEO_IDS.fetch(ref.provider, /\A\z/) }, message: "is not a video id of that provider" }
  validates :start_ms, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :end_ms, numericality: { only_integer: true, greater_than: :start_ms }, if: -> { start_ms.is_a?(Integer) }
  validates :end_ms, presence: true
end
