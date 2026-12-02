# frozen_string_literal: true

require "test_helper"

# The hidden sets are request-wide answers, memoized per viewer. A class
# method called on a relation runs in that relation's scope, so a set first
# asked for inside Post.where(...) was computed from that relation's posts
# alone, and the narrowed answer was then served to every query after it in
# the request (review 2026-11-20). CreatorVisibility.memoized computes them
# outside the caller's scope.
class HiddenSetsIgnoreCallerScopeTest < ActiveSupport::TestCase
  context "A flagged tag on two posts" do
    setup do
      @admin = create(:admin_user)
      @member = create(:user)
      @a = as(@admin) { create(:post, tag_string: "scope_secret_r1 scope_only_r1 a") }
      @b = as(@admin) { create(:post, tag_string: "scope_secret_r1 scope_only_r1 b") }
      @other = as(@admin) { create(:post, tag_string: "a") }
      TagQuarantine.flag!(Tag.find_by!(name: "scope_secret_r1"), by: @admin)
    end

    should "hide the names only they carry when first asked inside a relation naming one of them" do
      inside = Post.where(id: @a.id).scoping { CreatorVisibility.hidden_tag_names_among(@member, %w[scope_only_r1 a]) }

      assert_equal %w[scope_only_r1], inside.sort
      assert_equal %w[scope_only_r1], CreatorVisibility.hidden_tag_names_among(@member, %w[scope_only_r1 a]).sort, "the memo keeps the whole set"
    end

    should "not be emptied when first asked for inside a relation naming neither" do
      inside = Post.where(id: @other.id).scoping { CreatorVisibility.hidden_tag_names(@member) }

      assert_includes inside, "scope_only_r1"
      assert_includes CreatorVisibility.hidden_tag_names(@member), "scope_only_r1"
      assert_not_includes inside, "a"
    end
  end
end
