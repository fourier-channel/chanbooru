# frozen_string_literal: true

# A HELD gallery (gallery gift; coordinator #1389, approved 2026-12-13): one
# the Owner builds for a creator known only by their creator tag, before they
# have a Matrix account. It has no Matrix ID until the creator claims it, so
# matrix_id becomes nullable, and held_since says since when it has waited.
# Exactly one of the two is set: a gallery is a Matrix identity's or held.
#
# EXPAND ONLY. Every gallery in use has a Matrix ID and no held_since, so
# the check holds for every existing row, and code from before this release
# reads them unchanged. The unique index on matrix_id stays: Postgres lets
# any number of NULLs past it.
class HoldCreatorGalleries < ActiveRecord::Migration[7.1]
  def change
    change_table :creator_galleries, bulk: true do |t|
      t.datetime :held_since
      t.change_null :matrix_id, true
      t.check_constraint "(matrix_id IS NULL) = (held_since IS NOT NULL)", name: "creator_galleries_matrix_id_or_held"
    end
  end
end
