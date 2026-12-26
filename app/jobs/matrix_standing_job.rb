# frozen_string_literal: true

# Asks fourier-auth for the standing of one account's Matrix account and
# stores it (MatrixStanding.ask!). Enqueued by MatrixStanding.ask_soon and by
# its own 15 second follow-up; never more than one per account at a time.
class MatrixStandingJob < ApplicationJob
  include GoodJob::ActiveJobExtensions::Concurrency

  queue_as :matrix_standing
  good_job_control_concurrency_with(enqueue_limit: 1, perform_limit: 1, key: -> { "matrix_standing:#{arguments.first}" })

  def job_timeout
    30.seconds
  end

  def perform(user_id, follow_up: false)
    user = User.find_by(id: user_id)
    return if user.nil? || !MatrixStanding.in_scope?(user)

    MatrixStanding.ask!(user, follow_up: follow_up)
  end
end
