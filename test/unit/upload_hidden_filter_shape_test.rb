# frozen_string_literal: true

require "test_helper"

# Upload.without_hidden_posts keeps the uploader's own rows. Written as
# NOT EXISTS (...) OR uploader_id = viewer, the OR stopped Postgres from
# planning the NOT EXISTS as an anti-join, and a moderator's /uploads page
# scanned the whole table: cancelled at 60 s on production, 2026-12-22. With
# the uploader exception inside the subquery it is one anti-join, 6 ms for
# the same page (coordinator #2935, boo.83). Which rows it keeps is proven by
# hidden_duplicate_upload_test and upload_source_hidden_test.
class UploadHiddenFilterShapeTest < ActiveSupport::TestCase
  should "keep the uploader's own rows inside the NOT EXISTS, with no OR beside it" do
    moderator = create(:moderator_user)
    sql = Upload.without_hidden_posts(moderator).to_sql

    assert_not_nil Post.hidden_from(moderator), "a moderator has a hidden set, so the filter is not a no-op"
    assert_match(/NOT \(?EXISTS/i, sql)
    assert_no_match(/\bOR\b\s*\(?\s*"uploads"\."uploader_id"/i, sql)
    assert_match(/"?uploads"?\."?uploader_id"? IS DISTINCT FROM #{moderator.id}/, sql)
  end
end
