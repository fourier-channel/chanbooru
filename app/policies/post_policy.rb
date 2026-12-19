# frozen_string_literal: true

class PostPolicy < ApplicationPolicy
  include PostingAccounts::Policy

  def show_seq?
    true
  end

  def random?
    true
  end

  # Fork: and only a post the user may write to (Post#writable_by?), so every
  # policy that asks this one -- AITagPolicy#tag?, and any added later --
  # holds the same line as Post.find_writable! (second review, 2026-10-08).
  def update?
    unbanned? && record.visible? && record.writable_by?(user)
  end

  # Fork: the posting bots only (PostingAccounts, operator ruling 2026-10-07).
  def create?
    unbanned? && record.uploader == user && may_post?
  end

  def revert?
    update?
  end

  def copy_notes?
    update?
  end

  def mark_as_translated?
    update?
  end

  def confirm_move_favorites?
    user.is_approver?
  end

  # Fork: only onto a parent this user may be told of (Post#parent_id_shown_to)
  # -- the option on the page confirmed a parent its creator hid (second
  # review, 2026-10-08); with none, the answer is a post with no parent's.
  def move_favorites?
    unbanned? && user.is_approver? && record.fav_count > 0 && record.parent_id_shown_to(user).present?
  end

  def regenerate?
    user.is_moderator?
  end

  def delete?
    unbanned? && user.is_approver? && !record.is_deleted?
  end

  # fourier: the Modulation post page's ( jail | delete ) pill. The bar is
  # delete?'s -- an unbanned approver -- WITHOUT delete?'s "not already
  # deleted", because the pill is exactly the control you use on a deleted
  # post (to undelete it, or to unjail it while it stays deleted). Each
  # transition then answers for itself: undeleting is a PostApproval with
  # upstream's own refusals, deleting is delete?.
  def moderate?
    unbanned? && user.is_approver?
  end

  def destroy?
    delete?
  end

  def ban?
    unbanned? && user.is_approver? && !record.is_banned?
  end

  def unban?
    unbanned? && user.is_approver? && record.is_banned?
  end

  def expunge?
    user.is_admin?
  end

  def visible?
    record.visible?(user)
  end

  # Whether this viewer may hold the file identifiers for this post.
  #
  # visible? answers about gating, rating and banned artists -- it says nothing
  # about deletion, and a deleted post is visible? to everyone. So md5 and the
  # file URLs were being handed out for deleted posts to anyone who asked,
  # including through the API. Anonymous visitors are stopped further down by
  # fourier-auth, but a signed-in ordinary account has a session that satisfies
  # the media gate, so for them the md5 on the page was the whole of the lock.
  #
  # The uploader keeps theirs. Someone appealing their own deletion should be
  # able to look at what was deleted.
  def can_see_media?
    return false unless visible?
    return true unless record.is_deleted?

    user.can_see_deleted_posts? || (!user.is_anonymous? && record.uploader_id == user.id)
  end

  def can_use_mode_menu?
    user.is_gold?
  end

  def rate_limit_for_index(request:)
    { action: "posts:index:atom", rate: 1.0 / 2.seconds, burst: 50 } if request.format.atom?
  end

  def rate_limit_for_create(**_options)
    # if record.invalid?
    #   { action: "posts:create:invalid", rate: 1.0 / 1.second, burst: 1 }
    # elsif user.is_contributor?
    if imminent_get?
      { action: "posts:create", rate: 1.0 / 1.minute, burst: 1 }
    elsif user.is_contributor?
      # 6/min -> 30/min for the first-party importers (operator, 2026-08-12),
      # superseded 2026-09-13 by 30 -> 60. Both rulings kept, because the second
      # one only makes sense against the first.
      #
      # 2026-08-12 reasoning, which was correct at the time: 6/min is tuned for
      # a human uploading by hand; fourier-sampling and the bridge are trusted
      # and rate-limited upstream. The real constraint is this box, which also
      # serves Matrix, and "each create costs an R2 fetch plus variant rendering
      # plus rclone writes".
      #
      # WHY THAT NO LONGER DESCRIBES THIS BUCKET. Those three costs belong to
      # uploads:create, not to posts:create. They were attributed here because
      # sampling did both back-to-back per object, so the pair was
      # indistinguishable from one operation. Sampling now hands the booru the
      # BYTES at ingest (upload[files][0]) instead of a URL to fetch back out of
      # R2, which separates them: uploads:create does the decode, the variant
      # render and the rclone writes, and keeps its own 24/min ceiling in
      # UploadPolicy. What is left here is a row insert plus tag processing.
      #
      # So this is not a relaxation of the measured constraint -- the constraint
      # stayed where the work stayed. 24/min on uploads:create remains the real
      # ingest ceiling and is deliberately NOT touched by this change.
      #
      # 60 -> 120/min (operator, 2026-10-03, asking to raise the poster's cap):
      # "It's been stable at 53/m but I can't tell if it's because that's where it plateaus
      # naturally ... With my 3090 doing the tagger work, the box's CPU is no longer as
      # contested as it used to be."
      # The 53/min was not a plateau: the poster paced itself 1100 ms apart to
      # stay under this bucket and artist_commentaries:write. Both rise
      # together, with the uploads:create ceiling, or the bottleneck only moves.
      # The values are Danbooru.config.importer_posts_create_rate_limit, live in
      # production (2026-12-19): 120/min, burst 120, as of this writing.
      limit = Danbooru.config.importer_posts_create_rate_limit
      { action: "posts:create", rate: limit[:per_minute] / 60, burst: limit[:burst] }
    elsif user.posts.active.exists?(created_at: ..1.hour.ago)
      { action: "posts:create", rate: 2.0 / 1.minute, burst: 30 } # 120 per hour, 150 in first hour
    elsif user.posts.exists?(created_at: ..1.hour.ago)
      { action: "posts:create", rate: 1.0 / 1.minute, burst: 15 } # 60 per hour, 75 in first hour
    else
      # { action: "posts:create", rate: 1.0 / 2.0.minutes, burst: 2 } # 30 per hour, 32 in first hour
      { action: "posts:create", rate: 1.0 / 2.0.minutes, burst: 15 } # 30 per hour, 45 in first hour
    end
  end

  def imminent_get?
    post_id = Post.maximum(:id).to_i
    post_id > 1_000_000 && (post_id.ceil(-6) - post_id) <= 100
  end

  def permitted_attributes_for_create
    [
      :upload_id, :media_asset_id, :upload_media_asset_id, :tag_string, :rating, :parent_id, :source, :is_pending,
      :source_created_at, :source_created_at_precision,
      { artist_commentary: %i[original_title original_description translated_title translated_description] },
      { clip: %i[provider video_id start_ms end_ms] }, # fork: Waveboard, see PostClipReference
    ]
  end

  # XXX For UploadsController#show action
  def permitted_attributes_for_show
    [
      :tag_string, :rating, :parent_id, :source, :is_pending,
      { artist_commentary: %i[original_title original_description translated_title translated_description] },
    ]
  end

  def permitted_attributes_for_update
    %i[tag_string old_tag_string parent_id old_parent_id source old_source rating old_rating has_embedded_notes]
  end

  def api_attributes
    attributes = super
    attributes += [:has_large, :has_visible_children, :media_asset]
    attributes += TagCategory.categories.map { |x| :"tag_string_#{x}" }
    attributes += [:file_url, :large_file_url, :preview_file_url] if can_see_media?
    attributes -= [:md5] unless can_see_media?
    # Fork: which of the search's own holds: values this post holds
    # (HoldsMatch). Only on a search that asked, beside the md5 it maps.
    attributes += [:holds] if can_see_media? && !record.holds.nil?
    # Fork: the interned rooms a Matrix post's image counts in (gate 3 for
    # posts) are the gate's own bookkeeping; posts sharing an id share a room.
    attributes - [:room_ids]
  end

  def html_data_attributes
    super + [:has_large?, :current_image_size]
  end
end
