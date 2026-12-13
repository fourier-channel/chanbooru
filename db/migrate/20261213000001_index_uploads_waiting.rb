# frozen_string_literal: true

# The hourly prune (Upload.prune!, the `expired` scope: status processing,
# created over four hours ago) read every upload to find the few still
# waiting. Measured 2026-12-13: 736 runs since 2026-11-12 on production,
# mean 448 ms, one at 9 s; on the dev copy (2.6M uploads, 1.3 GB) a parallel
# sequential scan, 1.7 s. No index served it: index_uploads_on_created_at
# is over every row, and the status filter matched almost none of them.
#
# A partial index over the uploads not yet finished. It holds only those
# rows, so it stays tiny however large the table grows, and an upload leaves
# it the moment it completes or fails.
#
# CONCURRENTLY, as the uploads table takes writes continuously; so
# disable_ddl_transaction!. A failed run leaves an INVALID index: drop it
# (SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid) and re-run.
class IndexUploadsWaiting < ActiveRecord::Migration[7.1]
  disable_ddl_transaction!

  def up
    add_index :uploads, :created_at, where: "status IN ('pending', 'processing')", name: "index_uploads_waiting_on_created_at",
                                     algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :uploads, name: "index_uploads_waiting_on_created_at", algorithm: :concurrently, if_exists: true
  end
end
