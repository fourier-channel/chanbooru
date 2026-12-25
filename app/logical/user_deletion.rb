# frozen_string_literal: true

# Delete a user's account. Deleting an account really just deactivates the
# account, it doesn't fully delete the user from the database. It wipes their
# username, password, account settings, favorites, and saved searches, and logs
# the deletion.
class UserDeletion
  include ActiveModel::Validations

  attr_reader :user, :deleter, :password, :verification_code, :request

  validate :validate_deletion

  # Initialize a user deletion.
  #
  # @param user [User] the user to delete
  # @param deleter [User] the user performing the deletion
  # @param password [String] the user's password (for confirmation)
  # @param verification_code [String] the 2FA code or a backup code, asked of a
  #   2FA account whose Matrix sign-in stands in for its password
  # @param request the HTTP request (for logging the deletion in the user event log)
  def initialize(user:, deleter: user, password: nil, verification_code: nil, request: nil)
    @user = user
    @deleter = deleter
    @password = password
    @verification_code = verification_code
    @request = request
  end

  # Delete the account, if the deletion is allowed.
  #
  # @return [Boolean] True if the deletion was successful, false otherwise.
  def delete!
    return false if invalid?

    user.with_lock do
      rename
      reset_password

      if user == deleter
        UserEvent.create_from_request!(user, :user_deletion, request)
        SessionLoader.new(request).logout(user)
        # Fork: the account keeps its Matrix link, so the next request would
        # bring it back and sign it in (MatrixAccount#restore), undoing the
        # deletion the viewer just asked for. Held back in this browser as a
        # sign-out is, until they ask for it back from the login page. Set
        # after the logout, which empties the session.
        matrix_id = Danbooru.config.matrix_accounts_from_identity? && FourierIdentity.current(request)
        request.session[:matrix_signed_out] = matrix_id.downcase if matrix_id.present?
      else
        ModAction.log("deleted user ##{user.id}", :user_delete, subject: user, user: deleter)
      end

      async_delete_user
    end

    true
  end

  def undelete!
    user.with_lock do
      # Fork: two requests may bring the account back at once
      # (MatrixAccount#restore); the second finds it back already.
      next unless user.is_deleted?

      user.update!(is_deleted: false, password: password)
      UserNameChangeRequest.create!(user: user, desired_name: user.user_name_change_requests.order(id: :desc).first.original_name, original_name: user.name)
      # Fork: its owner bringing it back is their own act, as the deletion
      # was (the user event below records it): no mod action.
      ModAction.log("undeleted user ##{user.id}", :user_undelete, subject: user, user: deleter) unless deleter == user
      UserEvent.create_from_request!(user, :user_undeletion, request) if request.present?
    end
  end

  # Calls `delete_user`.
  def async_delete_user
    DeleteUserJob.perform_later(user)
  end

  def delete_user
    delete_user_data
    delete_user_settings
  end

  def delete_user_data
    user.api_keys.destroy_all
    user.forum_topic_visits.destroy_all
    user.saved_searches.destroy_all
    user.favorite_groups.is_private.destroy_all
    user.login_sessions.active.find_each(&:revoke!)

    user.post_votes.active.negative.find_each do |vote|
      vote.soft_delete!(updater: user)
    end

    if user.enable_private_favorites
      user.favorites.destroy_all
      user.post_votes.active.positive.find_each do |vote|
        vote.soft_delete!(updater: user)
      end
    end
  end

  def delete_user_settings
    user.email_address = nil
    user.last_logged_in_at = nil
    user.last_forum_read_at = nil
    user.totp_secret = nil
    user.backup_codes = nil

    User::USER_PREFERENCE_BOOLEAN_ATTRIBUTES.each do |attribute|
      user.send("#{attribute}=", false)
    end

    %w[time_zone comment_threshold default_image_size favorite_tags blacklisted_tags custom_style per_page theme].each do |attribute|
      user[attribute] = User.column_defaults[attribute]
    end

    user.save!
  end

  # Fork: a deleted account keeps its Matrix link, whoever deleted it.
  # Otherwise the next request would make a new account under the freed name,
  # without the old one's level or the creators' blocks on it, and #undelete!
  # could not give the name back. One its owner deleted comes back when they
  # sign in with the same Matrix account again (MatrixAccount#restore); one
  # the site staff deleted does not.
  def reset_password
    user.update!(is_deleted: true, password: SecureRandom.hex(16))
  end

  def rename
    UserNameChangeRequest.create!(user: user, desired_name: "user_#{user.id}", original_name: user.name, is_deletion: true)
  end

  def validate_deletion
    # boo.122 B: deleting renames the account to user_<id>, freeing a name
    # that carries authority (User.pinned_names).
    if User.normalize_name(user.name).in?(User.pinned_names) && !deleter&.is_owner?
      errors.add(:base, "#{user.name} is one of the booru's own accounts (the jail panel, a posting bot or the system user): only the site owner deletes it. Ask the site owner")
    end

    if user == deleter
      # Fork: the Matrix sign-in stands in for the password, not for a second
      # factor, as in SessionLoader#reauthenticate.
      if user.matrix_verified?(request) && user.totp.present?
        user.limit_2fa_attempts!

        if !user.totp.verify(verification_code) && !user.verify_backup_code!(verification_code)
          errors.add(:base, "Two-factor code is incorrect: enter the 6-digit code from your authenticator app, or a backup code")
        end
      elsif !user.authenticate_password(password) && !user.matrix_verified?(request)
        errors.add(:base, "Password is incorrect")
      end

      if user.is_moderator?
        errors.add(:base, "#{user.level_string.pluralize} cannot delete their account")
      end

      if user.is_banned?
        errors.add(:base, "You cannot delete your account if you are banned")
      end
    else
      if !user.policy(deleter).deactivate?
        errors.add(:base, "You cannot delete an account belonging to another user")
      end

      if user.is_gold?
        errors.add(:base, "You cannot delete a privileged account")
      end
    end
  end
end
