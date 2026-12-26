# frozen_string_literal: true

# What fourier-auth last said about the Matrix account a booru account is
# linked to (MatrixStanding): good, locked, deactivated, gone or never-known;
# null means never asked. confirmed_at is when fourier-auth confirmed it with
# MAS; asked_at is when the booru last asked, whatever came back.
class AddMatrixStandingToUsers < ActiveRecord::Migration[7.1]
  def change
    change_table :users, bulk: true do |t|
      t.string :matrix_standing
      t.datetime :matrix_standing_confirmed_at
      t.datetime :matrix_standing_asked_at
    end
  end
end
