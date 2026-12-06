# frozen_string_literal: true

# A Waveboard clip's reference to the work it was sliced from (PostClipReference):
# the provider, the video's id there, and the slice's begin and end in
# milliseconds. One per post. It is never the post's source -- a clip post's
# source stays its mxc, so the media gate keeps it inside its rooms -- and
# nothing that releases media reads it. The booru stores the id; it never
# fetches the video.
class CreatePostClipReferences < ActiveRecord::Migration[8.1]
  def change
    create_table :post_clip_references do |t|
      t.references :post, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :provider, null: false
      t.string :video_id, null: false
      t.integer :start_ms, null: false
      t.integer :end_ms, null: false
      t.timestamps
    end

    add_check_constraint :post_clip_references, "provider = 'youtube'", name: "post_clip_references_provider"
    add_check_constraint :post_clip_references, "provider <> 'youtube' OR video_id ~ '^[A-Za-z0-9_-]{11}$'", name: "post_clip_references_youtube_id"
    add_check_constraint :post_clip_references, "start_ms >= 0 AND start_ms < end_ms", name: "post_clip_references_slice"
  end
end
