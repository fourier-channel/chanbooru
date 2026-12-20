# frozen_string_literal: true

require "test_helper"

# The hidden-name lists (banished, flagged, the jail tag) reach the database
# as ONE text[] literal, not as ARRAY['a','b',...]. pg_stat_statements gives
# every length of an ARRAY[...] list its own queryid, so each banish or
# unbanish turned the same statement into a "new" one and the slow-statement
# lamp fired on it (coordinator #2838, #2840). One literal is one constant:
# the statement keeps its queryid whatever the lists hold.
class HiddenNameListsStableShapeTest < ActiveSupport::TestCase
  include TagQuarantineTestHelper

  # The statement with every constant replaced, as pg_stat_statements
  # normalizes it: two lists that differ only in their contents give the
  # same shape, and two of different lengths written ARRAY[...] do not.
  def shape(sql)
    sql.gsub(/'(?:[^']|'')*'/, "$").gsub(/\b\d+\b/, "$")
  end

  context "The hidden-name lists" do
    setup do
      Danbooru.config.stubs(:banished_posts_withheld?).returns(true)
      @admin = create(:admin_user)
      @member = create(:user)
      banish_tags!("r4_banned_one")
    end

    should "keep the name-hiding condition's shape when a name is banished" do
      before = CreatorVisibility.name_hiding_condition(@member)
      banish_tags!("r4_banned_two")
      after = CreatorVisibility.name_hiding_condition(@member)

      assert_includes after, "r4_banned_two"
      assert_no_match(/ARRAY\['/, after)
      assert_equal shape(before), shape(after)
    end

    should "keep the search row filter's shape when a name is banished" do
      condition = -> { PostQuery.new("a", current_user: @member).with_implicit_metatags.hidden_tags_condition }
      before = condition.call
      banish_tags!("r4_banned_two")
      after = condition.call

      assert_includes after, "r4_banned_two"
      assert_no_match(/ARRAY\['/, after)
      assert_equal shape(before), shape(after)
    end

    should "keep the autocomplete question's shape when the candidates change" do
      one = as(@admin) { create(:post, tag_string: "r4_cand_a r4_cand_b r4_banned_one") }
      sql = []
      callback = ->(*, payload) { sql << payload[:sql] if payload[:sql].include?("AS candidate") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        CreatorVisibility.hidden_tag_names_among(@member, %w[r4_cand_a])
        CreatorVisibility.hidden_tag_names_among(@member, %w[r4_cand_a r4_cand_b])
      end

      assert one.persisted?
      assert_equal 2, sql.size, "both questions reached the database"
      assert_no_match(/ARRAY\['/, sql.last)
      assert_equal shape(sql.first), shape(sql.last)
    end

    # A tag name may hold a double quote, a backslash or a brace
    # (TagNameValidator refuses none of them past the first character), all
    # of which an array literal must escape.
    context "holding a name an array literal must escape" do
      setup do
        @odd = 'r4_q"uo\\te{x}'
        @post = as(@admin) { create(:post, tag_string: "r4_plain r4_only_odd") }
        @post.update_columns(tag_string: "r4_plain r4_only_odd #{@odd}") # rubocop:disable Rails/SkipsModelValidations -- the name is the fixture, not how a post gains it
        Tag.find_or_create_by_name(@odd).update_columns(post_count: 1) # rubocop:disable Rails/SkipsModelValidations -- the count the tag would have; name_hiding_bound sums it
      end

      should "not hide the post before the name is banished" do
        assert_includes Post.user_tag_match("r4_plain", @member).to_a, @post
        assert_empty CreatorVisibility.hidden_tag_names_among(@member, %w[r4_only_odd])
      end

      should "hide the post and its names once it is" do
        banish_tags!(@odd)

        assert_includes CreatorVisibility.name_hiding_condition(@member), "r4_q"
        assert_not_includes Post.user_tag_match("r4_plain", @member).to_a, @post
        assert_equal %w[r4_only_odd], CreatorVisibility.hidden_tag_names_among(@member, %w[r4_only_odd])
      end
    end
  end
end
