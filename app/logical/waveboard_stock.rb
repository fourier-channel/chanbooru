# frozen_string_literal: true

# THE WAVEBOARD STOCK LIBRARY (technetium docs/design/IMMERSIVE_CONTENT_POSTING.md
# sections 3-5; coordinator ruling, post #325 point 3). A stock item is a post
# carrying TAG; the library is a booru search (tags=stock). A stock item opens
# outside its rooms -- Gate 3 lets every viewer reach it, as a post placed on a
# public gallery is reached (MatrixViewerRooms.condition,
# Post#hidden_by_matrix_rooms?, MediaDoorAsk.closed_outside_rooms?) -- up to
# the reader's rank: every other gate still hides it from whoever may not see
# it, and a post whose every placement was redacted stays hidden.
#
# Only its vote approval adds the tag (Post#list_in_stock!); staff take it off
# (Post#validate_stock_tag_change). Staff never list an item: approval is by
# the vote threshold (screening, not curation; design section 10).
module WaveboardStock
  TAG = "stock"

  # Gate 3's row condition for a listed item, on the tag index's own
  # expression (index_posts_on_string_to_array_tag_string).
  CONDITION = "string_to_array(posts.tag_string, ' ') @> ARRAY['#{TAG}']".freeze

  module_function

  # @param post [Post] read from tag_string, so a post loaded without the
  #   column reads it rather than guess
  def listed?(post)
    tags = post.has_attribute?(:tag_string) ? post.tag_string : Post.unscoped.where(id: post.id).pick(:tag_string)
    tags.to_s.split.include?(TAG)
  end
end
