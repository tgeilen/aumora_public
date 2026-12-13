require "test_helper"

class DemoChatRecorderTest < ActiveSupport::TestCase
  # Answers every prompt except the "Plan" ones, which error out.
  class FakeAi
    def chat_stream(payload, auth:)
      raise "household memory must never be sent" unless payload[:household].nil?
      raise "auth missing" unless auth.start_with?("Bearer ")

      if payload[:question].include?("€1M")
        yield %({"type":"error","message":"provider down"}\n)
      else
        yield %({"type":"tool_call","id":"t1","name":"list_holdings","args":{"x":1}}\n{"type":"tool_result","id":"t1","ok":true}\n)
        yield %({"type":"text","content":"Answer to #{payload[:question]}"}\n{"type":"done","answer":"a","usage":{"input_tokens":1}}\n)
      end
    end
  end

  test "records each example prompt, keeps an old answer when a run fails" do
    old = DemoChatAnswer.create!(prompt: "Could I reach €1M by 2045 saving €1,000/mo?", group_label: "Plan",
                                 events: [ { "type" => "done", "answer" => "old" } ], recorded_at: 1.week.ago)
    DemoChatAnswer.create!(prompt: "A retired prompt", group_label: "Old", events: [], recorded_at: 1.week.ago)

    result = DemoChatRecorder.new(ai_client: FakeAi.new).call

    assert_equal PublicDemo.prompt_list.size - 1, result[:recorded].size
    assert_equal [ old.prompt ], result[:failed].keys
    assert_equal "old", old.reload.events.first["answer"]
    refute DemoChatAnswer.exists?(prompt: "A retired prompt")

    answer = DemoChatAnswer.find_by!(prompt: "How concentrated am I?")
    assert_equal %w[tool_call tool_result text done], answer.events.map { |e| e["type"] }
    refute answer.events.first.key?("args")
    refute answer.events.last.key?("usage")
    assert_equal "Understand", answer.group_label
  end
end
