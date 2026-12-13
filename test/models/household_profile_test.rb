require "test_helper"

class HouseholdProfileTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "hh@test.com", password: "password123",
                         password_confirmation: "password123", confirmed_at: Time.current)
  end

  test "merge_facts merges and stringifies keys" do
    profile = @user.build_household_profile
    profile.merge_facts(goal: "retire by 2045")
    profile.merge_facts("risk_tolerance" => "moderate")
    profile.save!

    assert_equal({ "goal" => "retire by 2045", "risk_tolerance" => "moderate" }, profile.reload.memory)
  end

  test "a blank value forgets a fact" do
    profile = @user.create_household_profile!(memory: { "goal" => "x", "risk_tolerance" => "moderate" })
    profile.merge_facts("goal" => "")

    assert_equal({ "risk_tolerance" => "moderate" }, profile.memory)
  end

  test "household_memory is empty without a profile" do
    assert_equal({}, @user.household_memory)
  end
end
