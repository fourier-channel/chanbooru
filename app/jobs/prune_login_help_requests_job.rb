# frozen_string_literal: true

# A job that runs hourly to expire, erase and delete Login Help requests by
# LoginHelpRequest.prune!. Spawned by {DanbooruMaintenance}.
class PruneLoginHelpRequestsJob < ApplicationJob
  def perform
    LoginHelpRequest.prune!
  end
end
