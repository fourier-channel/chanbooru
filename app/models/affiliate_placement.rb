# frozen_string_literal: true

# Where an affiliate program's link is placed on our surfaces, and where its
# disclosure sits. US FTC rules require a plain disclosure next to an
# affiliate link, so a live placement with none is a fault.
class AffiliatePlacement < ApplicationRecord
  belongs_to :affiliate_program, inverse_of: :placements

  normalizes :location, :disclosure, with: ->(text) { text.to_s.strip }
  validates :location, presence: true, length: { maximum: 500 }
  validates :disclosure, length: { maximum: 2000 }

  def fault?
    live? && disclosure.blank?
  end
end
