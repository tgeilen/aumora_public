require "test_helper"

class AiClientTest < ActiveSupport::TestCase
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

  test "chat returns parsed body on success" do
    ok = FakeResponse.new(success: true, body: { "answer" => "Apple is your largest position." })
    AiClient.stub(:post, ok) do
      assert_equal({ "answer" => "Apple is your largest position." }, AiClient.chat({ question: "?" }))
    end
  end

  test "chat wraps non-2xx responses in AiClient::Error" do
    bad = FakeResponse.new(success: false, body: nil, code: 502)
    AiClient.stub(:post, bad) do
      error = assert_raises(AiClient::Error) { AiClient.chat({ question: "?" }) }
      assert_match(/502/, error.message)
    end
  end

  test "chat wraps connection errors in AiClient::Error" do
    AiClient.stub(:post, ->(*) { raise Errno::ECONNREFUSED }) do
      error = assert_raises(AiClient::Error) { AiClient.chat({ question: "?" }) }
      assert_match(/unreachable/, error.message)
    end
  end

  test "health returns parsed body on success" do
    ok = FakeResponse.new(success: true, body: { "status" => "ok" })
    AiClient.stub(:get, ok) do
      assert_equal({ "status" => "ok" }, AiClient.health)
    end
  end
end
