# frozen_string_literal: true

class AITagPolicy < ApplicationPolicy
  # Fork: admin only while Danbooru.config.media_asset_indexes_admin_only?
  # (coordinator #2935, boo.83); show? and search? follow index?.
  def index?
    !Danbooru.config.media_asset_indexes_admin_only? || user.is_admin?
  end

  def tag?
    unbanned? && record.post.present? && policy(record.post).update?
  end
end
