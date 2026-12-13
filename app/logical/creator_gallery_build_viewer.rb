# frozen_string_literal: true

# The viewer a HELD gallery is built as (gallery gift; coordinator #1389,
# approved 2026-12-13): the booru account its creator will have once they
# claim it. A new Member, every rating (the Developer's ruling A: these
# creators are not held in safe mode), who owns exactly the creator tags the
# gallery holds an approved claim on -- so a hidden prefix's posts under that
# tag are theirs to see, and nothing else of the Owner's reach is.
#
# Never saved. Its id is the gallery's id negated: a value no row holds, so
# every per-user lookup (groups, rules, favorites, owned galleries) finds
# nothing, as it would for a brand-new account. A nil id would not: a lookup
# by user_id = NULL matches every unlinked gallery.
class CreatorGalleryBuildViewer < User
  attr_accessor :gallery

  def self.for(gallery)
    viewer = new(name: "built_for_#{gallery.id}", level: User::Levels::MEMBER, age_check_pending: false, enable_safe_mode: false,
                 created_at: Time.zone.now)
    viewer.id = -gallery.id
    viewer.gallery = gallery
    viewer.readonly!
    viewer
  end

  # Run a block as this viewer: CurrentUser is the viewer, safe mode off, and
  # no request, so nothing the request carries -- the Owner's Matrix identity,
  # their rooms, their own creator pages -- reaches what the block decides.
  def as_current(&)
    CurrentUser.set(user: self, safe_mode: false, request: nil, &)
  end
end
