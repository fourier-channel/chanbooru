# frozen_string_literal: true

# Login Help requests (LoginHelpRequest; fourier-auth docs/login-help.md,
# coordinator #530). A row is the request's audit record and lives a year;
# contact and note are the asker's free text and are erased 7 days after the
# decision; source_digest is a keyed digest of the address, for the per-source
# limit, and is erased after a day. No raw address is ever stored.
class CreateLoginHelpRequests < ActiveRecord::Migration[8.1]
  def change
    create_table :login_help_requests do |t|
      t.text :username, null: false
      t.text :contact
      t.text :note
      t.text :status, null: false, default: "open"
      t.text :source_digest
      t.references :decider, foreign_key: { to_table: :users }
      t.datetime :decided_at
      t.boolean :sign_out_all, null: false, default: false
      t.datetime :link_expires_at
      t.timestamps
    end

    add_check_constraint :login_help_requests, "status IN ('open', 'approved', 'denied', 'expired')", name: "login_help_requests_status"
    add_check_constraint :login_help_requests, "(status = 'open') = (decided_at IS NULL)", name: "login_help_requests_decided"
    # One open request per account, held by the database, not only by the check.
    add_index :login_help_requests, :username, unique: true, where: "status = 'open'", name: "index_login_help_requests_one_open"
    add_index :login_help_requests, [:username, :created_at]
    add_index :login_help_requests, :source_digest, where: "source_digest IS NOT NULL"
  end
end
