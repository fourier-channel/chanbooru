# frozen_string_literal: true

# One post card, for the gallery's grid and the strips of the subject pages
# alike (coordinator #1143/#1146). A box holding the post's link, so the
# actions sit beside the link rather than in it: a button inside a link is
# not valid HTML. The box carries the card's class, the blacklist's marker
# and the card data, so the blocklist hides the whole card, actions
# included, and every script that reads a card reads the box.
#
# What the card shows and who may act on it is decided in core
# (PostCards#card_acts); this only draws it. post_card_actions.js does the
# clicking.
class ModulationPostCardComponent < ApplicationComponent
  # The favourite's name on this interface, written into the button's title
  # and accessible name (Developer, 2026-12-12: resonating is an upvote too).
  RESONANCE = "Resonance"

  attr_reader :post, :surface

  # @param post [Post] a post the surface lists for its viewer
  # @param surface [PostCards] the surface deciding the card's data and actions
  # @param off [Boolean] outside the gallery window's box (is-off)
  def initialize(post:, surface:, off: false)
    super
    @post = post
    @surface = surface
    @off = off
  end

  def card_classes
    ["modgal-card", PostCards::BLACKLIST_POST, ("modgal-card--spoiler" if post.is_deleted?), ("is-off" if @off)].compact.join(" ")
  end

  def acts
    @acts ||= surface.card_acts(post)
  end

  def voted?(dir)
    acts[:vote] == dir
  end
end
