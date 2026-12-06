# frozen_string_literal: true

# Count the Waveboard stock votes of one submitted post, or of every
# submitted post when no id is given (a newer Voice+ set landed, so any
# count that waited, or whose voters changed, is due again).
class WaveboardStockCountJob < ApplicationJob
  queue_as :default

  def perform(post_id = nil)
    posts = Post.where(id: StockSubmission.select(:post_id))
    posts = posts.where(id: post_id) if post_id
    posts.find_each { WaveboardStock.count!(it) }
  end
end
