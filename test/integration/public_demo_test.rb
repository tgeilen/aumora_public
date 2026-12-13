require "test_helper"

# The public, no-login demo: a shared read-only account with a sample portfolio
# and a chat that replays recorded answers instead of calling the AI.
class PublicDemoTest < ActionDispatch::IntegrationTest
  setup do
    provider = EtfProvider.create!(name: "iShares Demo")
    Etf.create!(ticker: "EUNL", name: "Core MSCI World", provider: provider, price_usd: 100, price_usd_at: Time.current)
    Asset.create!(identifier: "AAPL", name: "Apple", asset_type: "equity", price_usd: 200, price_usd_at: Time.current)

    post "/api/v1/demo_session", as: :json
    assert_response :ok
    @token = response.parsed_body["token"]
    @portfolio_id = response.parsed_body["portfolio_id"]
    @auth = { "Authorization" => "Bearer #{@token}" }
  end

  test "a demo session needs no login and is the same shared account every time" do
    user = User.find_by!(demo_account: true)
    assert response.parsed_body.dig("user", "demo_account")
    assert user.portfolios.find(@portfolio_id).demo?

    post "/api/v1/demo_session", as: :json
    assert_equal @portfolio_id, response.parsed_body["portfolio_id"]
    assert_equal 1, User.where(demo_account: true).count
    assert_equal 1, user.portfolios.count
  end

  test "the demo can't look up ISINs, which creates records and calls OpenFIGI" do
    get "/api/v1/resolve_isin", params: { isin: "IE00B4L5Y983" }, headers: @auth
    assert_response :forbidden
    assert response.parsed_body["demo"]
  end

  test "reads work, writes are refused" do
    get "/api/v1/portfolios/#{@portfolio_id}", headers: @auth, as: :json
    assert_response :ok
    get "/api/v1/users/current", headers: @auth, as: :json
    assert response.parsed_body["demo_account"]

    entry = PortfolioEntry.where(portfolio_id: @portfolio_id).first
    [
      -> { post "/api/v1/portfolios", params: { portfolio: { name: "x" } }, headers: @auth, as: :json },
      -> { patch "/api/v1/portfolios/#{@portfolio_id}", params: { portfolio: { name: "x" } }, headers: @auth, as: :json },
      -> { delete "/api/v1/portfolios/#{@portfolio_id}", headers: @auth, as: :json },
      -> { put "/api/v1/portfolios/#{@portfolio_id}/entries/#{entry.id}", params: { entry: { shares: 1 } }, headers: @auth, as: :json },
      -> { post "/api/v1/portfolios/#{@portfolio_id}/household_memory", params: { facts: { goal: "x" } }, headers: @auth, as: :json },
      -> { post "/api/v1/portfolios/#{@portfolio_id}/conversations", params: { title: "x" }, headers: @auth, as: :json },
      -> { post "/api/v1/portfolios/#{@portfolio_id}/chat", params: { question: "hi" }, headers: @auth, as: :json },
      -> { patch "/api/v1/users/active_portfolio", params: { portfolio_id: nil }, headers: @auth, as: :json },
      -> { delete "/api/v1/users/#{User.find_by!(demo_account: true).id}", headers: @auth, as: :json }
    ].each do |request|
      request.call
      assert_response :forbidden
      assert response.parsed_body["demo"]
    end

    assert_equal "Demo portfolio", Portfolio.find(@portfolio_id).name
    assert_equal 2, Portfolio.find(@portfolio_id).portfolio_entries.count + Portfolio.find(@portfolio_id).portfolio_asset_entries.count
    assert_empty User.find_by!(demo_account: true).household_memory
  end

  test "the demo account cannot be destroyed, even outside the API" do
    user = User.find_by!(demo_account: true)
    refute user.destroy
    assert User.exists?(user.id)
    assert Portfolio.exists?(@portfolio_id)
  end

  test "the chat replays a recorded answer and never calls the AI" do
    DemoChatAnswer.create!(prompt: "How concentrated am I?", group_label: "Understand", position: 1, recorded_at: Time.current,
                           events: [ { "type" => "text", "content" => "Fairly." }, { "type" => "done", "answer" => "Fairly." } ])

    get "/api/v1/demo/prompts", headers: @auth, as: :json
    assert_equal [ { "label" => "Understand", "prompts" => [ "How concentrated am I?" ] } ], response.parsed_body["groups"]

    no_ai = ->(*) { flunk "the demo must not call the AI" }
    AiClient.stub(:chat_stream, no_ai) do
      post "/api/v1/portfolios/#{@portfolio_id}/chat/stream", params: { question: "How concentrated am I?" }, headers: @auth, as: :json
      events = response.body.lines.map { |l| JSON.parse(l) }
      assert_equal %w[text done], events.map { |e| e["type"] }
      assert_equal "Fairly.", events.first["content"]

      post "/api/v1/portfolios/#{@portfolio_id}/chat/stream", params: { question: "Should I buy gold?" }, headers: @auth, as: :json
      events = response.body.lines.map { |l| JSON.parse(l) }
      assert_equal "done", events.last["type"]
      assert_match(/example questions/, events.first["content"])
    end
  end

  test "the stock analysis is served only from cache" do
    get "/api/v1/portfolios/#{@portfolio_id}/instrument_analysis", params: { refs: "AAPL" }, headers: @auth, as: :json
    assert_response :ok
    assert_equal "demo", response.parsed_body["status"]
  end
end
