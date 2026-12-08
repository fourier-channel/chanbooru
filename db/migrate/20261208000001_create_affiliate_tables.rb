# frozen_string_literal: true

# The affiliations tracker (coordinator #537, design #841): affiliate programs,
# their dated status history, where their links are placed with where each
# placement's disclosure sits, and earnings entered by hand. Business records
# only: no account credential for any network is stored, ever
# (test/unit/affiliate_program_test.rb guards the column names).
class CreateAffiliateTables < ActiveRecord::Migration[8.1]
  def change
    create_table :affiliate_programs do |t|
      t.text :name, null: false
      t.text :network, null: false, default: ""
      t.text :notes, null: false, default: ""
      t.timestamps
    end
    add_index :affiliate_programs, "lower(name)", unique: true, name: "index_affiliate_programs_on_lower_name"

    # A program's status is its latest row here, so every change keeps its date.
    create_table :affiliate_status_changes do |t|
      t.references :affiliate_program, null: false, foreign_key: { on_delete: :cascade }
      t.text :status, null: false
      t.date :changed_on, null: false
      t.references :recorder, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_check_constraint :affiliate_status_changes, "status IN ('researching', 'applied', 'approved', 'live', 'ended')", name: "affiliate_status_changes_status"

    # A live placement with no disclosure is a fault (US FTC: a plain
    # disclosure next to an affiliate link).
    create_table :affiliate_placements do |t|
      t.references :affiliate_program, null: false, foreign_key: { on_delete: :cascade }
      t.text :location, null: false
      t.boolean :live, null: false, default: false
      t.text :disclosure, null: false, default: ""
      t.timestamps
    end

    # Entered by hand from the network's reports. `source` leaves room for a
    # pull from the network later; today every row is 'manual'.
    create_table :affiliate_earnings do |t|
      t.references :affiliate_program, null: false, foreign_key: { on_delete: :cascade }
      t.date :period_start, null: false
      t.date :period_end, null: false
      t.decimal :amount, precision: 12, scale: 2, null: false
      t.text :currency, null: false
      t.text :source, null: false, default: "manual"
      t.references :recorder, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_check_constraint :affiliate_earnings, "currency ~ '^[A-Z]{3}$'", name: "affiliate_earnings_currency"
    add_check_constraint :affiliate_earnings, "period_end >= period_start", name: "affiliate_earnings_period"
  end
end
