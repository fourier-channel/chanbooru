# frozen_string_literal: true

# THE CREATOR-DATA CANARY (coordinator #1785, approved #1800). One row per
# message Fourier-chan owes a creator about someone else opening or changing
# their things: written from the ModAction that logged the act, spooled for
# the host unit that sends it, and marked sent from that unit's receipt. A row
# is the booru's record that the creator was told; the text itself leaves the
# spool once sent (condition 1), and the row keeps the event id.
#
# EXPAND ONLY: a new table.
class CreateCreatorCanaryAlerts < ActiveRecord::Migration[7.1]
  def change
    create_table :creator_canary_alerts do |t|
      t.references :creator_gallery, null: false, foreign_key: true
      t.references :mod_action, null: true, foreign_key: true
      t.string :kind, null: false
      t.string :recipient
      t.text :body, null: false
      t.string :state, null: false
      t.string :event_id
      t.datetime :sent_at
      t.string :problem
      t.timestamps
      t.index [:state, :created_at]
    end
  end
end
