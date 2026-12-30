# frozen_string_literal: true

# Few post versions remove any tag (under 1% on a copy of the live data), so
# the default sample of 30000 rows holds only a few hundred removed-tag
# arrays. A sample can then keep a single removed tag at about 1% and nothing
# else, and the planner estimates every other removed tag at 0.5% of the
# table: a cursor search for a rare removed tag walks the primary key across
# millions of rows instead of using the tag index. At this target the sample
# is ten times larger, rare tags stay in the statistics, and the estimate
# stays near the real count.
#
# The table's whole-table ANALYZE samples by its largest column target, so
# it reads ten times the rows it did.
class RaiseStatisticsTargetOnPostVersionsRemovedTags < ActiveRecord::Migration[7.1]
  def up
    execute "ALTER TABLE post_versions ALTER COLUMN removed_tags SET STATISTICS 1000"
    execute "ANALYZE post_versions (removed_tags)"
  end

  def down
    execute "ALTER TABLE post_versions ALTER COLUMN removed_tags SET STATISTICS -1"
    execute "ANALYZE post_versions (removed_tags)"
  end
end
