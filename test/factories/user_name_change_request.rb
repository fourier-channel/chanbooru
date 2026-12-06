FactoryBot.define do
  factory :user_name_change_request do
    user
    original_name { Faker::Internet.username }
    # Fork: unique, not Faker's: two requests drawing the same Faker name made
    # the second one "Desired name already taken" (deploy gate 2026-12-06T21:53Z,
    # BrowsingTierSurfacesTest, which makes several).
    desired_name { "nc_#{SecureRandom.hex(8)}" }
  end
end
