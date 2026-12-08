# frozen_string_literal: true

# One dated change of an affiliate program's status (AffiliateProgram), and
# the admin who recorded it.
class AffiliateStatusChange < ApplicationRecord
  belongs_to :affiliate_program, inverse_of: :history
  belongs_to :recorder, class_name: "User", optional: true

  validates :status, inclusion: { in: AffiliateProgram::STATUSES, message: "must be one of #{AffiliateProgram::STATUSES.join(", ")}" }
  validates :changed_on, presence: true
end
