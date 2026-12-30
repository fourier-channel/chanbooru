# frozen_string_literal: true

# THE JAIL LIST (FourierJailListing): the md5s the jail panel has jailed,
# held by the booru so it jails a matching post where the post lands.
#
# EXPAND ONLY: a new table.
class CreateFourierJailListings < ActiveRecord::Migration[7.1]
  def change
    create_table :fourier_jail_listings do |t|
      t.string :md5, null: false
      t.timestamps
      t.index :md5, unique: true
    end
  end
end
