require "test_helper"

# Access rules that matter once anyone can get a token (the public demo hands
# them out without a login): accounts are private to their owner, operator
# endpoints need a secret, and request sizes are bounded.
class ApiAccessTest < ActionDispatch::IntegrationTest
  setup do
    @alice = User.create!(email: "alice@example.com", password: "secret123", confirmed_at: Time.current)
    @bob = User.create!(email: "bob@example.com", password: "secret123", confirmed_at: Time.current)
    post "/api/v1/login", params: { user: { email: @alice.email, password: "secret123" } }, as: :json
    @auth = { "Authorization" => "Bearer #{response.parsed_body['token']}" }
  end

  test "a user can't read, change or delete another user's account" do
    get "/api/v1/users/#{@bob.id}", headers: @auth, as: :json
    assert_response :not_found
    assert_not_includes response.body, @bob.email

    patch "/api/v1/users/#{@bob.id}", params: { user: { email: "taken@example.com", password: "hijacked1", password_confirmation: "hijacked1" } },
                                      headers: @auth, as: :json
    assert_response :not_found
    assert_equal "bob@example.com", @bob.reload.email
    assert @bob.valid_password?("secret123")

    delete "/api/v1/users/#{@bob.id}", headers: @auth, as: :json
    assert_response :not_found
    assert User.exists?(@bob.id)
  end

  test "a user still reaches their own account by id or as current" do
    get "/api/v1/users/#{@alice.id}", headers: @auth, as: :json
    assert_response :ok
    assert_equal @alice.email, response.parsed_body["email"]
    get "/api/v1/users/current", headers: @auth, as: :json
    assert_response :ok
  end

  test "the ETF sync needs the operator token" do
    post "/api/v1/etfs/sync", as: :json
    assert_response :forbidden
    post "/api/v1/etfs/sync", headers: @auth, as: :json # signed in is not enough
    assert_response :forbidden

    with_env("ETF_SYNC_TOKEN" => "s3cret") do
      post "/api/v1/etfs/sync", headers: { "X-Sync-Token" => "wrong" }, as: :json
      assert_response :forbidden
    end
  end

  test "scenario lists are bounded" do
    portfolio = @alice.portfolios.create!(name: "Main")
    mutations = Array.new(26) { { action: "sell", ref: "AAPL", all: true } }
    post "/api/v1/portfolios/#{portfolio.id}/scenario", params: { mutations: mutations }, headers: @auth, as: :json
    assert_response :unprocessable_entity
  end

  private

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end
end
