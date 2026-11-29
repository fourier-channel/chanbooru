require "test_helper"

class VacuumDatabaseJobTest < ActiveJob::TestCase
  context "VacuumDatabaseJob" do
    # The nightly vacuum must never go parallel: a parallel index vacuum asks
    # /dev/shm for a segment sized from maintenance_work_mem (1GB), past the
    # postgres container's shm_size, and dies with PG::DiskFull.
    should "vacuum and analyze serially, with no parallel workers" do
      connection = ApplicationRecord.connection
      connection.stubs(:transaction_open?).returns(false)
      connection.expects(:execute).with { |sql| sql.squish.match?(/\AVACUUM \(ANALYZE, PARALLEL 0\)\z/i) }.once
      VacuumDatabaseJob.perform_now
    end

    should "do nothing inside a transaction" do
      ApplicationRecord.connection.expects(:execute).never
      VacuumDatabaseJob.perform_now
    end
  end
end
