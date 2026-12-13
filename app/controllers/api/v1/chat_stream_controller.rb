module Api
  module V1
    # Streaming variant of the chat endpoint (ROADMAP.md M3, Phase 2). Proxies the
    # AI service's newline-delimited JSON event stream straight to the client via
    # ActionController::Live, so tool calls and charts surface live during the wait.
    #
    # Isolated in its own controller because `include ActionController::Live`
    # affects every action in a controller; keeping it here leaves PortfoliosController's
    # many normal JSON actions untouched.
    class ChatStreamController < BaseController
      include ActionController::Live
      include AiChat

      def create
        portfolio = current_user.portfolios.find_by(id: params[:id])
        set_stream_headers

        if portfolio.nil?
          write_event(type: "error", message: "Portfolio not found")
        elsif chat_question.blank?
          write_event(type: "error", message: "Question is required")
        elsif demo_account?
          replay_demo_answer
        else
          with_ai_service_auth do |auth|
            AiClient.chat_stream(chat_payload(portfolio), auth: auth) do |chunk|
              response.stream.write(chunk)
            end
          end
        end
      rescue AiClient::Error => e
        write_event(type: "error", message: e.message)
      rescue ActionController::Live::ClientDisconnected, IOError
        # Client closed the tab/connection mid-stream — nothing to clean up.
      ensure
        response.stream.close
      end

      private

      def set_stream_headers
        response.headers["Content-Type"]     = "application/x-ndjson"
        response.headers["Cache-Control"]    = "no-cache"
        response.headers["X-Accel-Buffering"] = "no" # disable proxy buffering so events flush live
      end

      # The public demo never calls the AI: it replays the answer recorded for
      # an example prompt (DemoChatRecorder), paced like a live turn.
      DEMO_STEP_SECONDS = { "tool_call" => 0.5, "tool_result" => 0.15, "artifact" => 0.25, "text" => 0.35 }.freeze

      def replay_demo_answer
        answer = DemoChatAnswer.find_by(prompt: chat_question)
        unless answer
          message = "In the demo, Aumora answers the example questions. Create a free account to ask about your own portfolio."
          write_event(type: "text", content: message)
          write_event(type: "done", answer: message, context: nil)
          return
        end

        answer.events.each do |event|
          sleep DEMO_STEP_SECONDS.fetch(event["type"], 0)
          response.stream.write("#{event.to_json}\n")
        end
      end

      def write_event(event)
        response.stream.write("#{event.to_json}\n")
      end
    end
  end
end
