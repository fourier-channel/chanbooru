# frozen_string_literal: true

# Developer, 2026-12-12 (q-member-start-safe-mode, b): a new account starts at
# Member with safe mode locked on until it is age-checked. Existing rows take
# the default, false, so existing Members are unchanged; UserSignup and
# MatrixAccount set it on every account they make.
class AddAgeCheckPendingToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :age_check_pending, :boolean, null: false, default: false
  end
end
