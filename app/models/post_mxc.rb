# frozen_string_literal: true

# Every address of a post's image (GATE 3 FOR POSTS, fourier-basis
# docs/design/GATE3_MATRIX_POSTS.md): the post's own mxc:// source
# ('post_source', recorded when the post is made, and by migration
# 20261015000001 for the posts made before) and each re-upload of the same
# bytes the tunnel maps to it by md5 ('alias', POST /posts/:id/tag_sources
# with "mxc"). An mxc belongs to ONE post (UNIQUE mxc).
#
# posts.room_ids is derived from these rows and matrix_media, never written
# from anywhere else (.recompute_room_ids!):
#
#   {0}   not a Matrix post: no 'post_source' row and a source that is not an
#         mxc. A booru post whose bytes were later re-uploaded in Matrix keeps
#         {0}: its image is served by the booru door, which follows the post,
#         so the alias adds nothing to who may see it;
#   {..}  a Matrix post: the sorted union of the rooms of its mxcs that
#         fourier-auth has answered for, plus -1 if any of them is a site
#         asset;
#   {}    a Matrix post none of whose mxcs has an answer yet: nobody but the
#         pipeline sees it once the gate is on (fail closed).
class PostMxc < ApplicationRecord
  POST_SOURCE = "post_source"
  ALIAS = "alias"

  belongs_to :post

  # Map `post`'s own mxc:// source to it. False when that mxc already
  # belongs to another post: then this post has no answer to open it and
  # stays closed ({}), and the log says which.
  def self.record_post_source!(post)
    mapped = record!(post, post.source, POST_SOURCE) == post.id
    Rails.logger.warn("gate3: post ##{post.id}'s source #{post.source} already belongs to another post in post_mxcs; post ##{post.id} stays hidden from every viewer until that mapping is corrected (fix the post_mxcs row by hand)") unless mapped
    recompute_room_ids!([post.id])
    mapped
  end

  # Record the tunnel's report that `mxc` is another address of `post`'s
  # image. :accepted (also when already recorded) or :mxc_mapped_elsewhere.
  def self.record_alias!(post, mxc)
    return :mxc_mapped_elsewhere unless record!(post, mxc, ALIAS) == post.id

    recompute_room_ids!([post.id])
    :accepted
  end

  # Map `mxc` to `post` unless it belongs to a post already; the id of the
  # post it belongs to after the write.
  def self.record!(post, mxc, source)
    now = Time.zone.now
    insert_all([{ post_id: post.id, mxc: mxc, source: source, created_at: now, updated_at: now }], unique_by: :mxc)
    where(mxc: mxc).pick(:post_id)
  end
  private_class_method :record!

  # Recompute posts.room_ids for `post_ids` from post_mxcs and matrix_media
  # as they stand, each post locked first, so two writers touching different
  # mxcs of one post cannot each write a set missing the other's change (the
  # second waits, then reads what the first committed). A row whose set is
  # unchanged is not written.
  def self.recompute_room_ids!(post_ids)
    post_ids.uniq.sort.each_slice(500) do |ids|
      transaction do
        posts = Post.where(id: ids).order(:id).lock.pluck(:id, :source)
        maps = where(post_id: ids).pluck(:post_id, :mxc, :source).group_by(&:first)
        media = MatrixMedia.where(mxc: maps.values.flatten(1).map(&:second)).pluck(:mxc, :room_ids, :site_asset).index_by(&:first)
        posts.each do |id, source|
          rooms = room_ids_for(source, maps.fetch(id, []), media)
          Post.where(id: id).where("posts.room_ids IS DISTINCT FROM ?::integer[]", "{#{rooms.join(",")}}").update_all(room_ids: rooms)
        end
      end
    end
  end

  # The room set for a post with `source`, its post_mxcs rows `maps`
  # ([post_id, mxc, source]) and `media` ({ mxc => [mxc, room_ids, site_asset] }).
  def self.room_ids_for(source, maps, media)
    matrix = maps.any? { |_, _, kind| kind == POST_SOURCE } || source.to_s.start_with?("mxc://")
    return [MatrixViewerRooms::NOT_MATRIX] unless matrix

    known = maps.filter_map { |_, mxc, _| media[mxc] }
    rooms = known.flat_map(&:second)
    rooms << MatrixViewerRooms::SITE_ASSET if known.any?(&:third)
    rooms.uniq.sort
  end

  # THE POST'S PICTURE THROUGH A LIVE COPY (#4888 part 5). The mxc the booru
  # links `post`'s image at for `viewer`: its own source, unless every copy
  # there is gone (fourier-auth answered it with no room, and it is no site
  # asset) and an alias of it is live where this viewer can open it -- in a
  # room the viewer is in, or a site asset for a verified Matrix viewer --
  # and then that alias, the first by mxc. The door still decides who sees
  # it; this only names an upload the viewer's own rooms open. A source
  # fourier-auth has not answered for keeps its own link, so nothing changes
  # for a post whose source is alive or unknown. nil when the source is not
  # an mxc.
  def self.served_mxc(post, viewer = CurrentUser.user)
    source = post.source.to_s
    return nil unless source.start_with?("mxc://")

    copies = live_copies_of_dead_sources[post.id]
    return source if copies.blank?

    rooms = MatrixViewerRooms.ids(viewer)
    copy = copies.find { |media| media.room_ids.intersect?(rooms) || (media.site_asset && rooms.include?(MatrixViewerRooms::SITE_ASSET)) }
    copy ? copy.mxc : source
  end

  # The posts whose own source is answered with no room, each with its live
  # aliases as MatrixMedia rows, by mxc: { post_id => [media, ...] }. The
  # same for every viewer, so read once per request (a few rows: #4887
  # counted 2 such posts of 995). The rows are loaded as records so room_ids
  # arrives as integers; a plucked raw column arrives as its text form.
  def self.live_copies_of_dead_sources
    CreatorVisibility.memoized(:live_copies_of_dead_sources, nil) do
      pairs = joins(:post)
              .joins("JOIN matrix_media dead ON dead.mxc = posts.source AND dead.room_ids = '{}' AND NOT dead.site_asset")
              .joins("JOIN matrix_media live ON live.mxc = post_mxcs.mxc AND (live.room_ids <> '{}' OR live.site_asset)")
              .where(source: ALIAS)
              .order(:post_id, :mxc)
              .pluck(:post_id, :mxc)
      live = MatrixMedia.where(mxc: pairs.map(&:second)).index_by(&:mxc)
      pairs.group_by(&:first).transform_values { |rows| rows.map { |_, mxc| live.fetch(mxc) } }
    end
  end
end
