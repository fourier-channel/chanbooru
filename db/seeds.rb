require "securerandom"

User.create(
  name: Danbooru.config.system_user,
  password: SecureRandom.base64(32),
  level: User::Levels::MODERATOR,
  # It jails and edits gated posts for the site, so it sees them (gate 1 is
  # the account flag; the migration that added it set it here too).
  sees_restricted_posts: true,
)
