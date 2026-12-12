# frozen_string_literal: true

require "test_helper"

# THE POST CARD (coordinator #1143/#1146; Developer 2026-12-12, #1259): a box
# holding the post's link, so the actions can sit beside the link rather than
# in it (a button inside a link is not valid HTML). The box keeps the card's
# class and data, so the blocklist hides the whole card, actions included.
#
# The actions: resonance (the booru's favourite, which also upvotes) and up
# and down votes. The score is drawn only once the viewer has voted on the
# post, and the resonance count only once they resonate: hidden from view
# only, the card's data-score stays for the blocklist's score rule.
class ModulationPostCardComponentTest < ViewComponent::TestCase
  def draw(posts, user: @member)
    CurrentUser.scoped(user) do
      surface = PostStripSurface.new(relation: Post.where(id: Array(posts).map(&:id)).order(id: :desc), viewer: user, query: "")
      render_inline(ModulationPostStripComponent.new(surface: surface))
    end
  end

  setup do
    @member = create(:user, created_at: 2.weeks.ago)
    @post = create(:post, score: 7, fav_count: 3)
  end

  should "draw the card as a box holding the link, with the blocklist's marker and data on the box" do
    draw(@post)

    assert_css("div.modgal-card.blacklist-post[data-id='#{@post.id}'][data-tags][data-score='7']")
    assert_css("div.modgal-card > a.modgal-card-link[href^='/posts/#{@post.id}'] > img.modgal-thumb")
    assert_css("div.modgal-card > a.modgal-card-link > .modgal-card-id", text: "##{@post.id}")
    assert_no_css("a.modgal-card")
  end

  should "give a member resonance and both votes, beside the link, with no score or count before they act" do
    draw(@post)

    assert_css("div.modgal-card > .modgal-acts[data-post-id='#{@post.id}']")
    assert_no_css("a.modgal-card-link .modgal-act")
    assert_css(".modgal-act--resonance[aria-pressed='false'][title='Resonance'][aria-label='Resonance'] svg")
    assert_css(".modgal-act--vote[data-dir='up'][aria-pressed='false']")
    assert_css(".modgal-act--vote[data-dir='down'][aria-pressed='false']")
    assert_no_css(".modgal-score")
    assert_no_css(".modgal-act-count")
  end

  should "show the score once the viewer has voted, and which way" do
    vote = as(@member) { create(:post_vote, post: @post, user: @member, score: -1) }
    draw(@post)

    assert_css(".modgal-acts[data-vote-id='#{vote.id}']")
    assert_css(".modgal-act--vote[data-dir='down'][aria-pressed='true']")
    assert_css(".modgal-act--vote[data-dir='up'][aria-pressed='false']")
    assert_css(".modgal-score", text: @post.reload.score.to_s)
  end

  should "show resonance on, with the count, and the upvote it cast" do
    as(@member) { Favorite.create!(post: @post, user: @member) }
    draw(@post)

    assert_css(".modgal-acts.is-resonating .modgal-act--resonance[aria-pressed='true']")
    assert_css(".modgal-act--resonance .modgal-act-count", text: @post.reload.fav_count.to_s)
    assert_css(".modgal-act--vote[data-dir='up'][aria-pressed='true']")
    assert_css(".modgal-score", text: @post.score.to_s)
  end

  should "draw no actions for a viewer who may not resonate or vote" do
    draw(@post, user: User.anonymous)
    assert_css("div.modgal-card[data-id='#{@post.id}']")
    assert_no_css(".modgal-acts")

    restricted = create(:restricted_user)
    draw(@post, user: restricted)
    assert_no_css(".modgal-acts")
  end

  # A strip draws only posts the viewer may see; the gallery draws a listed
  # post past safe mode as its gated face, and that face takes no action.
  should "draw no actions on a gated card" do
    PostStripSurface.any_instance.stubs(:thumb_for).returns(nil)
    draw(@post)

    assert_css("div.modgal-card .modgal-thumb--gated")
    assert_no_css(".modgal-acts")
  end

  # Jail beside Report (Developer 2026-12-12, q-jail-beside-report): for
  # approvers and up, PostPolicy#moderate?, the post page pill's own rule.
  should "give an approver the jail on the card's top left, and a member none" do
    draw(@post)
    assert_no_css(".modgal-jail")

    approver = create(:approver_user, created_at: 2.weeks.ago)
    draw(@post, user: approver)
    assert_css("div.modgal-card > .modgal-mod[data-post-id='#{@post.id}'] > button.modgal-jail[data-act='jail'][title='Jail this post'][aria-label='Jail this post']")
    assert_no_css("a.modgal-card-link .modgal-jail")
  end

  should "read the viewer's own state for a page in one query each, not one per card" do
    posts = create_list(:post, 4)
    as(@member) { posts.first(2).each { |post| Favorite.create!(post: post, user: @member) } }

    queries = []
    counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].match?(/FROM "(favorites|post_votes)"/) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { draw(posts) }

    assert_equal(2, queries.size, queries.join("\n"))
    assert_css(".modgal-acts.is-resonating", count: 2)
  end
end
