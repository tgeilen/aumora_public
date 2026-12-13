require "test_helper"

class ConversationTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email: "conv@test.com", password: "password123",
                         password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = @user.portfolios.create!(name: "Conv PF")
  end

  test "holds ordered messages with events and counts them" do
    c = @portfolio.conversations.create!(title: "First")
    c.chat_messages.create!(role: "user", content: "hi")
    c.chat_messages.create!(role: "assistant", content: "hello",
                            events: [ { "type" => "text", "content" => "hello" } ])

    assert_equal 2, c.message_count
    assert_equal %w[user assistant], c.chat_messages.map(&:role)
    assert_equal "text", c.chat_messages.last.events.first["type"]
  end

  test "destroying a portfolio destroys its conversations and messages" do
    c = @portfolio.conversations.create!(title: "x")
    c.chat_messages.create!(role: "user", content: "hi")
    @portfolio.destroy

    assert_nil Conversation.find_by(id: c.id)
    assert_equal 0, ChatMessage.where(conversation_id: c.id).count
  end

  test "message role must be user or assistant" do
    c = @portfolio.conversations.create!(title: "x")
    assert_raises(ActiveRecord::RecordInvalid) { c.chat_messages.create!(role: "system", content: "x") }
  end
end
