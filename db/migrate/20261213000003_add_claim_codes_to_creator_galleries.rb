# frozen_string_literal: true

# CLAIM CODES (gallery gift; coordinator #1389 item 3, approved 2026-12-13).
# The Owner issues a one-time code on a held gallery and gets it to its
# creator by hand; the creator, signed in with Matrix, redeems it on the
# gallery and the gallery becomes theirs. Only the code's SHA-256 digest is
# kept, with the moment it stops working. A code lives only on a held
# gallery, and the digest and its expiry are set and cleared together.
#
# EXPAND ONLY: two nullable columns; every existing row has neither.
class AddClaimCodesToCreatorGalleries < ActiveRecord::Migration[7.1]
  def change
    change_table :creator_galleries, bulk: true do |t|
      t.string :claim_code_digest
      t.datetime :claim_code_expires_at
      t.check_constraint "(claim_code_digest IS NULL) = (claim_code_expires_at IS NULL)", name: "creator_galleries_claim_code_pair"
      t.check_constraint "claim_code_digest IS NULL OR held_since IS NOT NULL", name: "creator_galleries_claim_code_held"
    end
  end
end
