# frozen_string_literal: true

class UploadPolicy < ApplicationPolicy
  include PostingAccounts::Policy

  # Fork: the posting bots only (PostingAccounts, operator ruling 2026-10-07).
  def create?
    unbanned? && may_post?
  end

  def show?
    user.is_moderator? || record.uploader_id == user.id
  end

  def rate_limit_for_create(**_options)
    if record.invalid?
      { action: "uploads:create:invalid", rate: 1.0 / 1.second, burst: 1 }
    elsif user.is_builder?
      # 24/min -> 48/min (operator, 2026-09-13). The 24 was upstream's default
      # for danbooru.donmai.us (evazion, June 2025), never sized for this box,
      # and in 22,419 minutes of upload activity it had bound us for five. It
      # bound us immediately once fourier-sampling started handing the booru
      # the bytes at INGEST rather than at post time: live arrivals alone are
      # ~22/min, the pre-switch backlog the poster still creates by URL adds
      # ~9/min, and the tmpfs spool grew from 38 MB to 700 MB in an hour
      # against a bucket that could not take both. Measured cost of an asset
      # here is ~1.3s of decode, render and rclone writes, so 48/min is about
      # one core of six with 37 GB free -- and it is verified by asking the
      # running app, not by reading this file back.
      #
      # 48 -> 96/min (operator, 2026-10-03: the tagger moved to their 3090, so
      # the box's CPU is less contested). Raised LESS than the two posting
      # buckets because this is where the CPU goes: at ~1.3 s an asset, 96/min
      # is about two cores of six. Once the posting backlog drains, this is the
      # steady-state ceiling on posting.
      # The values are Danbooru.config.importer_uploads_create_rate_limit, live in
      # production (2026-12-19): 96/min, burst 120, as of this writing.
      limit = Danbooru.config.importer_uploads_create_rate_limit
      { action: "uploads:create", rate: limit[:per_minute] / 60, burst: limit[:burst] }
    elsif user.posts.active.exists?(created_at: ..4.hours.ago)
      { action: "uploads:create", rate: 8.0 / 1.minute, burst: 60 } # 480 per hour, 540 in first hour
    elsif user.posts.exists?(created_at: ..4.hours.ago)
      { action: "uploads:create", rate: 4.0 / 1.minute, burst: 30 } # 240 per hour, 270 in first hour
    elsif user.uploads.completed.exists?(created_at: ..4.hours.ago)
      { action: "uploads:create", rate: 2.0 / 1.minute, burst: 15 } # 120 per hour, 135 in first hour
    else
      { action: "uploads:create", rate: 1.0 / 1.minute, burst: 10 } # 60 per hour, 70 in first hour
    end
  end

  def permitted_attributes
    [:source, :referer_url, { files: {}}]
  end
end
