# frozen_string_literal: true

# A job that runs daily to vacuum the database. Spawned by {DanbooruMaintenance}.
class VacuumDatabaseJob < ApplicationJob
  # PARALLEL 0: no parallel index vacuum. A parallel vacuum shares its dead
  # tuple store with its workers in a dynamic shared memory segment sized from
  # maintenance_work_mem, and that segment lives in the container's /dev/shm.
  # With maintenance_work_mem at 1GB (docker-compose.yaml, 2026-11-22) the
  # segment wanted 1073778912 bytes, past shm_size 1gb, and every nightly run
  # from 2026-11-27 died with PG::DiskFull ("could not resize shared memory
  # segment") after 96 tables -- posts unvacuumed since 2026-11-24. A serial
  # vacuum keeps that store in the backend's own memory. Raising shm_size
  # instead would need the postgres container recreated. Pinned by
  # test/jobs/vacuum_database_job_test.rb.
  STATEMENT = "VACUUM (ANALYZE, PARALLEL 0)"

  def perform
    # We can't perform vacuum inside a transaction. This happens during tests.
    return if ApplicationRecord.connection.transaction_open?
    ApplicationRecord.connection.execute(STATEMENT)
  end
end
