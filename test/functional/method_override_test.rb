# frozen_string_literal: true

require "test_helper"

# A form POST may name another method in `_method` (Rack::MethodOverride):
# Technetium sends its DELETEs that way, as CORS-simple POSTs. A `_method`
# of GET or HEAD is not honoured: the request stays a POST, so it reaches
# the POST action and keeps its forgery check, instead of being turned into
# a read that skips it. Forgery protection is ON here (the test env turns
# it off).
class MethodOverrideTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user)
    @post = create(:post, rating: "g")
    # Signed in before the check is on: the helper posts the login form
    # without a token.
    login_as(@user)
    ActionController::Base.allow_forgery_protection = true
  end

  teardown do
    ActionController::Base.allow_forgery_protection = false
  end

  %w[GET get HEAD head].each do |method|
    should "keep a POST with _method=#{method} a POST, so its forgery check runs" do
      post posts_path, params: { _method: method }

      assert_response 403
    end
  end

  should "still turn a POST with _method=DELETE into a DELETE" do
    # /posts/:id has no POST route: a 403 here is the destroy action's
    # forgery check, which only a DELETE reaches.
    post post_path(@post), params: { _method: "DELETE" }

    assert_response 403
  end

  should "leave a real GET alone" do
    get posts_path

    assert_response :success
  end

  # Rails' own helper sends this shape as a POST with a method-override
  # header; test_helper sends it as a GET, so a test of a read reaches the
  # read. Here a POST would reach create and fail its forgery check.
  should "send a test's JSON GET with params as a GET" do
    get posts_path, params: { tags: "id:#{@post.id}" }, as: :json

    assert_response :success
    assert_equal("GET", request.request_method)
    assert_equal([@post.id], response.parsed_body.pluck("id"))
  end

  should "send a test's JSON GET with empty params as a GET" do
    get post_path(@post), params: {}, as: :json

    assert_response :success
    assert_equal("GET", request.request_method)
    assert_equal(@post.id, response.parsed_body["id"])
  end
end
