# frozen_string_literal: true

# The junk purge (coordinator, 2026-12-06, for the Developer: a junked thread
# is purged everywhere it lives, jailed images included). fourier-sampling
# names the md5s of a junked thread's images; for each one the booru removes
# the post and every byte it holds for it.
#
# Called on POST /fourier_jail/release.json {"purge": {"md5s": [...]}} by the
# jail panel's account (FourierJailController#purge), which is the sampling
# account. It reaches deleted posts because it reads the database, not the
# search, which hides them from that account.
#
# WHAT IT NEVER TOUCHES. Only the caller's own uploads: a post whose uploader
# is the caller, or, when the post is already gone, a media asset every
# upload of which was the caller's. A post a person uploaded is refused and
# named. A legal hold is refused too: a purge never removes one.
#
# WHAT IT REMOVES, per md5:
#   - the post, by Post#expunge! (logged as a mod action that keeps the md5,
#     until the Developer rules otherwise), with its rows -- versions, votes,
#     favorites, notes, comments, the fork's tag sources -- and its IQDB entry;
#   - every file of every media asset with that md5, whatever its status:
#     each variant (the full rendition of a static WebP or AVIF included,
#     which is stored outside the R2 keys sampling deletes), and each
#     variant's trash/ copy, which upstream's expunge (MediaAsset#trash!)
#     moves it to rather than deleting;
#   - the asset rows: its AI tags, metadata, upload records (and an upload
#     left with none), and the asset itself.
class JunkPurge
  class Invalid < StandardError; end

  MD5 = /\A[0-9a-f]{32}\z/
  # The most md5s one request purges; sampling pages a larger thread.
  MAX_MD5S = 200
  # The time one request spends starting purges. nginx gives up on the app at
  # 60 s and the app cuts itself at 65 s, mid-purge (a 504, 2026-12-07, at
  # about 3.2 s per md5). Past it no new md5 starts, and the rest are answered
  # "not reached" with resend: true; the first always starts.
  TIME_BUDGET = 40.seconds

  attr_reader :caller, :budget

  # @param caller [User] the account asking, whose uploads alone it removes
  # @param budget [ActiveSupport::Duration] see TIME_BUDGET
  def initialize(caller, budget: TIME_BUDGET)
    @caller = caller
    @budget = budget
  end

  # @param md5s [Array<String>] the md5s to purge
  # @return [Array<Hash>] one result per md5, in the order given
  # @raise [Invalid] for a missing, malformed or over-long list
  def purge!(md5s)
    raise Invalid, "purge.md5s must be a list of 1 to #{MAX_MD5S} md5s" unless md5s.is_a?(Array) && md5s.size.between?(1, MAX_MD5S)

    bad = md5s.map(&:to_s).grep_v(MD5)
    raise Invalid, "md5 must be 32 lowercase hex characters: #{bad.first(3).map { it.truncate(40) }.join(", ")}" if bad.any?

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + budget.to_f
    md5s.map(&:to_s).uniq.each_with_index.map do |md5, i|
      next not_reached(md5) if i > 0 && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      purge_one!(md5)
    end
  end

  private

  def not_reached(md5)
    { md5: md5, expunged: false, resend: true, reason: "not reached: this request used its #{budget.to_i} s; resend this md5" }
  end

  def purge_one!(md5)
    post = Post.find_by(md5: md5)
    assets = MediaAsset.where(md5: md5).to_a
    refusal = refusal_for(post, assets)
    return { md5: md5, expunged: false, reason: refusal } if refusal

    CurrentUser.scoped(caller) do
      Post.transaction do
        FourierTagSource.where(post_id: post.id).delete_all if post
        post&.expunge!(caller, files: :keep)
      end
    end
    assets.each { |asset| purge_asset!(asset) }
    { md5: md5, expunged: true, post_id: post&.id }.compact
  end

  # Why this md5 is not the caller's to purge, or nil when it is.
  def refusal_for(post, assets)
    if post
      return "uploaded by someone else (post ##{post.id}): a purge removes only #{caller.name}'s own uploads" unless post.uploader_id == caller.id
      return "a legal hold (troll jail: radioactive): a purge never removes one" if post.legal_hold?

      nil
    elsif assets.empty?
      "no such post or file"
    else
      uploaders = Upload.where(id: UploadMediaAsset.where(media_asset_id: assets.map(&:id)).select(:upload_id)).distinct.pluck(:uploader_id)
      "no post, and its file was not uploaded by #{caller.name} alone" unless uploaders == [caller.id]
    end
  end

  # Every file of the asset, its trash copies, and its rows.
  def purge_asset!(asset)
    asset.variants.each do |variant|
      variant.delete_file!
      asset.storage_service.delete("/trash/#{variant.file_path}")
    end

    MediaAsset.transaction do
      AITag.where(media_asset_id: asset.id).delete_all
      MediaMetadata.where(media_asset_id: asset.id).delete_all
      upload_ids = UploadMediaAsset.where(media_asset_id: asset.id).pluck(:upload_id)
      UploadMediaAsset.where(media_asset_id: asset.id).delete_all
      Upload.where(id: upload_ids).where.not(UploadMediaAsset.where("upload_media_assets.upload_id = uploads.id").arel.exists).delete_all
      asset.delete
    end
  end
end
