# frozen_string_literal: true

# Who submitted a post to the Waveboard stock library, and when
# (WaveboardStock). Made when the post gains `stock_submitted`, kept while it
# is submitted or in stock -- it names who submitted an approved item --
# and removed when staff take the post out of both. last_count holds the
# last answer of WaveboardStock.count!: the net, the held and ineligible
# votes, or why counting waits.
class StockSubmission < ApplicationRecord
  belongs_to :post
  belongs_to :submitter, class_name: "User", optional: true
end
