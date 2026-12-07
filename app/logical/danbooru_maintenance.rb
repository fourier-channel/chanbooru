# frozen_string_literal: true

module DanbooruMaintenance
  module_function

  def hourly
    queue PrunePostsJob
    queue PruneRateLimitsJob
    # Fork: RegeneratePostCountsJob is NOT here: it runs hourly at :43, on its
    # own clock in config/initializers/clockwork.rb, off the hour (2026-10-19).
    queue PruneUploadsJob
    queue PruneJobsJob
    queue PruneBansJob
    # Fork: IP addresses and user agents live IpDataPruner::MAX_AGE (operator
    # 2026-11-01). Hourly, not daily, so they outlive it by at most an hour
    # rather than a day.
    queue PruneIpDataJob
    # Fork: Login Help requests: the source digest after a day, the contact and
    # note 7 days after the decision, the row after a year (LoginHelpRequest).
    queue PruneLoginHelpRequestsJob
    # LandingShowcaseRefreshJob is NOT here any more: it runs on its own
    # clock in config/initializers/clockwork.rb, every
    # LandingShowcaseCache::REFRESH_EVERY, because hourly was far too long for
    # the front page (operator, 2026-09-19).
    # queue AmcheckDatabaseJob
  end

  def daily
    queue PrunePostDisapprovalsJob
    queue PruneBulkUpdateRequestsJob
    queue BigqueryExportAllJob
    queue VacuumDatabaseJob
  end

  def weekly
    queue RetireTagRelationshipsJob
    queue DmailInactiveApproversJob
  end

  def monthly
    queue PruneApproversJob
  end

  def queue(job)
    Rails.logger.level = :info if !Rails.env.local?
    DanbooruLogger.info("Queueing #{job.name}")
    ApplicationRecord.connection.verify!
    job.perform_later
  rescue Exception => e # rubocop:disable Lint/RescueException
    DanbooruLogger.log(e)
    raise e if Rails.env.test?
  end
end
