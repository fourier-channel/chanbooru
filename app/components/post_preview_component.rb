# frozen_string_literal: true

class PostPreviewComponent < ApplicationComponent
  # The default size of standalone thumbnails not in a gallery. See also
  # PostGalleryComponent::DEFAULT_SIZE for the default size of thumbnails in a gallery.
  DEFAULT_SIZE = "180"

  SIZES = %w[150 180 225 225w 270 270w 360 540 720]

  with_collection_parameter :post
  renders_one :footer

  attr_reader :post, :tags, :size, :classes, :html, :show_deleted, :link_target, :recommended, :show_votes, :fit, :save_data, :current_user, :options

  delegate :external_link_to, :time_ago_in_words_tagged, :duration_to_hhmmss, :render_post_votes, :empty_heart_icon, :sound_icon, to: :helpers
  delegate :image_width, :image_height, :file_ext, :file_size, :duration, :is_animated?, to: :media_asset
  delegate :media_asset, to: :post

  # @param post [Post] The post to show the thumbnail for.
  # @param tags [String] The current tag search, if any.
  # @param size [String] The size of the thumbnail. One of "150", "180", "225",
  #   "225w", "270", "270w", or "360".
  # @param classes [String] A list of CSS classes to apply to the container.
  # @param html [Hash] A list of HTML attributes to apply to the container.
  # @param show_deleted [Boolean] If true, show thumbnails for deleted posts.
  #   If false, hide thumbnails of deleted posts.
  # @param show_votes [Boolean] If true, show scores and vote buttons beneath the thumbnail.
  # @param save_data [Boolean] If true, save data by not serving higher quality thumbnails
  #   on 2x pixel density displays. Default: false.
  # @param link_target [ApplicationRecord] What the thumbnail links to (default: the post).
  # @param current_user [User] The current user.
  # @param fit [Symbol] If `:fixed`, make the thumbnail container a fixed size
  #   (e.g. 180x180), even if the thumbnail image is smaller than that. If `:compact`,
  #   make the thumbnail container shrink to the same size as the thumbnail image.
  def initialize(post:, tags: "", size: DEFAULT_SIZE, classes: nil, html: {}, show_deleted: false, show_votes: false, link_target: post, recommended: nil, save_data: CurrentUser.save_data, fit: :compact, current_user: CurrentUser.user, **options)
    super
    @post = post
    @tags = tags.presence
    @size = size.presence || DEFAULT_SIZE
    @classes = classes
    @html = html
    @show_deleted = show_deleted
    @show_votes = show_votes
    @link_target = link_target
    @recommended = recommended
    @fit = fit
    @save_data = save_data
    @current_user = current_user
    @options = options
  end

  # hidden_as_banished? as well: a list built without the implicit metatags
  # (a profile's upload strip, for one) must not draw what a search would
  # have withheld from an admin whose reveal is off.
  #
  # And every other reason a post does not exist for this viewer
  # (Post#hidden_beyond_deletion?: a hidden creator prefix, 2026-10-07; its
  # creator's panel, 2026-10-08): the parent/children strip and other lists
  # built without the implicit metatags would draw it otherwise. Not the
  # whole of hidden_from?: show_deleted is this method's own rule.
  #
  # Class methods, so they are the ONE answer an interface's own card list
  # asks (GallerySurface, PostStripSurface) rather than restating them.
  #
  # Two questions, split (2026-11-18). listed?: does this post exist for this
  # viewer in a list at all -- not banned or taken down past their level
  # (Post#banblocked?), not deleted unless the list asks for deleted posts,
  # not banished, not hidden beyond deletion. A post that fails it is never
  # drawn in any form: a card for it, even a gated one, names its id and so
  # its existence. drawable?: listed and visible (Post#visible?), which is
  # upstream's render? unchanged -- visible? repeats banblocked?. A listed
  # post that is not visible (safe mode) is one an interface may still draw
  # as a gated face, where upstream omits it.
  def self.listed?(post, viewer, show_deleted: false)
    post.present? && !post.banblocked?(viewer) && (!post.is_deleted? || show_deleted) && !post.hidden_as_banished?(viewer) &&
      !post.hidden_beyond_deletion?(viewer)
  end

  def self.drawable?(post, viewer, show_deleted: false)
    listed?(post, viewer, show_deleted: show_deleted) && post.visible?(viewer)
  end

  def render?
    self.class.drawable?(post, current_user, show_deleted: show_deleted)
  end

  def article_attrs
    { class: [classes, *preview_class].compact.join(" "), **data_attributes, **html }
  end

  def variant
    case size
    when "150", "180"
      media_asset.variant("180x180")
    when "225", "225w"
      media_asset.variant("360x360")
    when "270", "270w"
      media_asset.variant("360x360")
    when "360"
      media_asset.variant("360x360")
    when "540", "720"
      media_asset.variant("720x720")
    else
      media_asset.variant("180x180")
    end
  end

  def tooltip
    "#{post.tag_string} rating:#{post.rating} score:#{post.score}"
  end

  def preview_class
    klass = ["post-preview"]
    klass << "captioned" if recommended
    klass << "post-status-pending" if post.is_pending?
    klass << "post-status-flagged" if post.is_flagged?
    klass << "post-status-deleted" if post.is_deleted?
    # Fork: the relatives that exist for this viewer, not the stored columns
    # (Post#parent_id_shown_to; second review, 2026-10-08).
    klass << "post-status-has-parent" if post.parent_id_shown_to(current_user)
    klass << "post-status-has-children" if post.has_visible_children?(current_user)
    klass << "post-preview-show-votes" if show_votes
    klass << "post-preview-fit-#{fit}"
    klass << "post-preview-#{size}"
    klass
  end

  def data_attributes
    {
      "data-id" => post.id,
      "data-tags" => post.tag_string,
      "data-rating" => post.rating,
      "data-flags" => post.status_flags,
      "data-score" => post.score,
      "data-uploader-id" => post.uploader_id,
    }
  end

  # Fork: anything with a length, so a sound clip (which is not an animation)
  # shows its sound icon too.
  def has_sound?
    duration.present? && post.has_tag?("sound")
  end
end
