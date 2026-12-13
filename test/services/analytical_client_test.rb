require "test_helper"

class AnalyticalClientTest < ActiveSupport::TestCase
  class FakeResponse
    def initialize(success:, body:, code: 200)
      @success = success
      @body = body
      @code = code
    end

    def success? = @success
    def parsed_response = @body
    def code = @code
  end

  test "returns parsed body on success" do
    ok = FakeResponse.new(success: true, body: { "source" => "yahoo_finance" })
    AnalyticalClient.stub(:post, ok) do
      assert_equal({ "source" => "yahoo_finance" }, AnalyticalClient.valuation([]))
    end
  end

  test "wraps non-2xx responses in AnalyticalClient::Error" do
    bad = FakeResponse.new(success: false, body: nil, code: 500)
    AnalyticalClient.stub(:post, bad) do
      error = assert_raises(AnalyticalClient::Error) { AnalyticalClient.valuation([]) }
      assert_match(/500/, error.message)
    end
  end

  test "wraps connection errors in AnalyticalClient::Error" do
    AnalyticalClient.stub(:post, ->(*) { raise Errno::ECONNREFUSED }) do
      error = assert_raises(AnalyticalClient::Error) { AnalyticalClient.valuation([]) }
      assert_match(/unreachable/, error.message)
    end
  end

  test "projection posts payload and returns parsed body" do
    ok = FakeResponse.new(success: true, body: { "terminal" => { "p50" => 611405.0 } })
    AnalyticalClient.stub(:post, ok) do
      assert_equal({ "terminal" => { "p50" => 611405.0 } },
                   AnalyticalClient.projection(value: 65000, years: 19))
    end
  end

  test "health returns parsed body on success" do
    ok = FakeResponse.new(success: true, body: { "status" => "ok" })
    AnalyticalClient.stub(:get, ok) do
      assert_equal({ "status" => "ok" }, AnalyticalClient.health)
    end
  end

  test "health wraps connection errors in AnalyticalClient::Error" do
    AnalyticalClient.stub(:get, ->(*) { raise Errno::ECONNREFUSED }) do
      assert_raises(AnalyticalClient::Error) { AnalyticalClient.health }
    end
  end
end
