require "test_helper"
require "rake"

# The owner's user management: accounts are created by hand with a password the
# admin hands over, so no sign-up or email verification is needed.
class AdminUsersTest < ActionDispatch::IntegrationTest
  setup do
    @admin = User.create!(email: "owner@example.com", password: "secret123", admin: true)
    @member = User.create!(email: "friend@example.com", password: "secret123")
    @admin_auth = auth_for(@admin)
  end

  test "an admin lists users and creates one with a generated password that works" do
    get "/api/v1/admin/users", headers: @admin_auth, as: :json
    assert_response :ok
    assert_includes response.parsed_body.map { |u| u["email"] }, "friend@example.com"
    assert response.parsed_body.find { |u| u["email"] == "owner@example.com" }["admin"]

    post "/api/v1/admin/users", params: { user: { email: " New@Example.com " } }, headers: @admin_auth, as: :json
    assert_response :created
    password = response.parsed_body["password"]
    assert_match(/\A\w{4}-\w{4}-\w{4}-\w{4}\z/, password)
    assert_equal "new@example.com", response.parsed_body.dig("user", "email")
    assert_not response.parsed_body.dig("user", "admin")

    post "/api/v1/login", params: { user: { email: "new@example.com", password: password } }, as: :json
    assert_response :ok
  end

  test "creating with a chosen password, and duplicates are refused" do
    post "/api/v1/admin/users", params: { user: { email: "chosen@example.com", password: "my-own-pass" } }, headers: @admin_auth, as: :json
    assert_response :created
    assert_equal "my-own-pass", response.parsed_body["password"]

    post "/api/v1/admin/users", params: { user: { email: "friend@example.com" } }, headers: @admin_auth, as: :json
    assert_response :unprocessable_entity
  end

  test "an admin resets another user's password" do
    post "/api/v1/admin/users/#{@member.id}/password", headers: @admin_auth, as: :json
    assert_response :ok
    assert @member.reload.valid_password?(response.parsed_body["password"])
    assert_not @member.valid_password?("secret123")
  end

  test "an admin deletes another user, never themselves or the demo account" do
    delete "/api/v1/admin/users/#{@member.id}", headers: @admin_auth, as: :json
    assert_response :no_content
    assert_not User.exists?(@member.id)

    delete "/api/v1/admin/users/#{@admin.id}", headers: @admin_auth, as: :json
    assert_response :unprocessable_entity
    assert User.exists?(@admin.id)

    demo = PublicDemo.user
    delete "/api/v1/admin/users/#{demo.id}", headers: @admin_auth, as: :json
    assert_response :unprocessable_entity
    assert User.exists?(demo.id)
  end

  test "non-admins and the demo account don't see the panel" do
    member_auth = auth_for(@member)
    get "/api/v1/admin/users", headers: member_auth, as: :json
    assert_response :not_found
    post "/api/v1/admin/users", params: { user: { email: "x@example.com" } }, headers: member_auth, as: :json
    assert_response :not_found
    assert_not User.exists?(email: "x@example.com")

    post "/api/v1/demo_session", as: :json
    demo_auth = { "Authorization" => "Bearer #{response.parsed_body['token']}" }
    get "/api/v1/admin/users", headers: demo_auth, as: :json
    assert_response :not_found
    delete "/api/v1/admin/users/#{@member.id}", headers: demo_auth, as: :json
    assert_includes [ 403, 404 ], response.status
    assert User.exists?(@member.id)

    reset! # drop the login session cookie
    get "/api/v1/admin/users", as: :json
    assert_response :unauthorized
  end

  test "the demo account can never be an admin" do
    demo = PublicDemo.user
    assert_not demo.update(admin: true)
  end

  test "changing your own password needs the current one" do
    member_auth = auth_for(@member)
    patch "/api/v1/users/current", params: { user: { current_password: "wrong", password: "newpass123", password_confirmation: "newpass123" } },
                                   headers: member_auth, as: :json
    assert_response :unprocessable_entity
    assert @member.reload.valid_password?("secret123")

    patch "/api/v1/users/current", params: { user: { current_password: "secret123", password: "newpass123", password_confirmation: "newpass123" } },
                                   headers: member_auth, as: :json
    assert_response :ok
    assert @member.reload.valid_password?("newpass123")
  end

  test "users:grant_admin gives an account admin rights" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("users:grant_admin")
    ENV["EMAIL"] = "Friend@Example.com"
    assert_output(/now an admin/) { Rake::Task["users:grant_admin"].execute }
    assert @member.reload.admin?
  ensure
    ENV.delete("EMAIL")
  end

  private

  def auth_for(user)
    post "/api/v1/login", params: { user: { email: user.email, password: "secret123" } }, as: :json
    { "Authorization" => "Bearer #{response.parsed_body['token']}" }
  end
end
