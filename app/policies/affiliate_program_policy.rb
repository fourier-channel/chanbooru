# frozen_string_literal: true

# The affiliations tracker is the admin's alone, to read and to edit
# (coordinator #537, #2588): moderators reach the dashboard it is drawn on and
# are refused here.
class AffiliateProgramPolicy < ApplicationPolicy
  def show?
    user.is_admin?
  end

  def update?
    show?
  end
end
