# frozen_string_literal: true

# The account flag gate 1 reads (User#sees_restricted_posts?): whether this
# account sees posts carrying Danbooru.config.restricted_tags. Every person
# starts without it, whatever their level, staff included; only an admin sets
# or clears it, on the user's admin page
# (Admin::UsersController#update_restricted_posts).
#
# The site's own accounts start with it, by name: the posting bots
# (Danbooru.config.fourier_posting_bot_names) and the system user. They edit
# and merge the posts they ingest, and an edit needs the post to be visible to
# the editor (PostPolicy#update?). Jailed posts are not this flag's: the jail
# withholds them from everyone but the pipeline on its own
# (TagBanishment.withholds_posts_from?), whatever the flag says.
class AddSeesRestrictedPostsToUsers < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :sees_restricted_posts, :boolean, null: false, default: false

    names = (Array(Danbooru.config.fourier_posting_bot_names) + [Danbooru.config.system_user]).map { |name| name.to_s.strip.downcase }.compact_blank
    flagged = update(ActiveRecord::Base.sanitize_sql(["UPDATE users SET sees_restricted_posts = TRUE WHERE lower(name) IN (?)", names]))
    say "sees_restricted_posts set on #{flagged} site account(s) of #{names.size} named"
  end

  def down
    remove_column :users, :sees_restricted_posts
  end
end
