# frozen_string_literal: true

# The account whose write vouches for a generation record, so the jail list
# follows a record only when a pipeline account filed it
# (FourierJailListing). Null on every record filed before this.
#
# EXPAND ONLY: a new nullable column.
class AddFiledByToFourierGenerationMetadata < ActiveRecord::Migration[7.1]
  def change
    add_column :fourier_generation_metadata, :filed_by_id, :bigint
  end
end
