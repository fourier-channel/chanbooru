# frozen_string_literal: true

# A Waveboard stock submission (StockSubmission): who tagged a post
# `stock_submitted`, and when -- the time an eligible voter's Matrix account
# must be older than. One per post, kept while the post is submitted or in
# stock, and the last count's answer (net, held, or why counting waits).
class CreateStockSubmissions < ActiveRecord::Migration[8.1]
  def change
    create_table :stock_submissions do |t|
      t.references :post, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.references :submitter, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.jsonb :last_count, null: false, default: {}
      t.datetime :counted_at
      t.timestamps
    end
  end
end
