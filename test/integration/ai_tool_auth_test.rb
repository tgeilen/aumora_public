require "test_helper"

# Regression for the prod "tool calls 401 → 302 to sign-in" bug: the browser stays
# authenticated by session cookie long after its localStorage JWT expires, and the
# chat endpoints used to forward that stale JWT to the AI service for tool callbacks.
class AiToolAuthTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email: "tool-auth@example.com", password: "secret123", confirmed_at: Time.current)
    @portfolio = @user.portfolios.create!(name: "Main")
  end

  test "unauthenticated */* API request gets a 401, not a redirect to the HTML sign-in" do
    get "/api/v1/portfolios/#{@portfolio.id}/snapshot", headers: { "Accept" => "*/*" }

    assert_response :unauthorized
  end

  test "chat hands the AI service a fresh, single-use token even when the browser JWT expired" do
    post "/api/v1/login", params: { user: { email: @user.email, password: "secret123" } }, as: :json
    browser_token = response.parsed_body["token"]

    travel 2.days do
      forwarded = nil
      fake_chat = ->(_payload, auth:) { forwarded = auth; { "answer" => "ok" } }

      AiClient.stub(:chat, fake_chat) do
        # Still authenticated by the session cookie despite the expired bearer.
        post "/api/v1/portfolios/#{@portfolio.id}/chat",
             params: { question: "hi" }, headers: { "Authorization" => "Bearer #{browser_token}" }, as: :json
      end

      assert_response :ok
      token = forwarded.delete_prefix("Bearer ")
      refute_equal browser_token, token
      payload = Warden::JWTAuth::TokenDecoder.new.call(token) # raises if expired
      assert_equal @user.id.to_s, payload["sub"]
      assert JwtDenylist.exists?(jti: payload["jti"]), "minted token must be revoked after the turn"
    end
  end

  test "logout clears the session cookie, not just the JWT" do
    post "/api/v1/login", params: { user: { email: @user.email, password: "secret123" } }, as: :json
    token = response.parsed_body["token"]

    delete "/api/v1/logout", headers: { "Authorization" => "Bearer #{token}" }, as: :json
    assert_response :no_content

    get "/api/v1/users/current", as: :json
    assert_response :unauthorized
  end
end
