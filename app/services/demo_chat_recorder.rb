# DemoChatRecorder — asks the real AI each of the public demo's example prompts
# against the demo portfolio and stores the full event stream as a
# DemoChatAnswer, which the demo then replays without calling the AI.
#
# A prompt whose run fails (AI error, no `done`) keeps its previous recording,
# so a bad run never blanks the demo. Re-run after changing the prompts or the
# sample portfolio, and periodically so the figures follow prices
# (DemoChatRecordJob, weekly).
class DemoChatRecorder
  def initialize(ai_client: AiClient)
    @ai_client = ai_client
  end

  # => { recorded: [prompt, …], failed: { prompt => reason } }
  def call
    user = PublicDemo.user
    portfolio = PublicDemo.portfolio(user)
    result = { recorded: [], failed: {} }

    PublicDemo.prompt_list.each_with_index do |(group, prompt), position|
      events = record(user, portfolio, prompt)
      DemoChatAnswer.find_or_initialize_by(prompt: prompt)
                    .update!(group_label: group, position: position, events: events, recorded_at: Time.current)
      result[:recorded] << prompt
    rescue AiClient::Error, ArgumentError => e
      result[:failed][prompt] = e.message
      Rails.logger.warn("[DemoChatRecorder] #{prompt.inspect} not recorded: #{e.message}")
    end

    # Prompts no longer offered are dropped.
    DemoChatAnswer.where.not(prompt: PublicDemo.prompt_list.map(&:last)).delete_all
    result
  end

  private

  def record(user, portfolio, prompt)
    buffer = +""
    with_auth(user) { |auth| @ai_client.chat_stream(payload(portfolio, prompt), auth: auth) { |chunk| buffer << chunk } }

    events = buffer.each_line.filter_map { |line| JSON.parse(line) if line.strip.present? }
    error = events.find { |e| e["type"] == "error" }
    raise ArgumentError, error["message"].to_s if error
    raise ArgumentError, "no answer (stream ended without done)" unless events.any? { |e| e["type"] == "done" }

    # Tool arguments and token usage aren't shown; keep what the client renders.
    events.map { |e| e.except("args", "usage") }
  rescue JSON::ParserError => e
    raise ArgumentError, "unreadable stream: #{e.message}"
  end

  # Mirrors AiChat#chat_payload for a fresh conversation. No household memory:
  # the demo account has none and must never get one.
  def payload(portfolio, prompt)
    rate = ExchangeRate.current_rate(PublicDemo::CURRENCY)&.to_f
    currency, rate = rate ? [ PublicDemo::CURRENCY, rate ] : [ PortfolioSnapshot::BASE_CURRENCY, 1.0 ]
    {
      question: prompt,
      snapshot: PortfolioSnapshot.new(portfolio).to_ai_context(currency: currency, rate: rate),
      history: [],
      portfolio_id: portfolio.id,
      currency: currency,
      household: nil
    }
  end

  # The AI service reads Core back as the demo account (still read-only there),
  # with a token revoked once the turn is done.
  def with_auth(user)
    token, jwt = Warden::JWTAuth::UserEncoder.new.call(user, :user, nil)
    yield "Bearer #{token}"
  ensure
    JwtDenylist.revoke_jwt(jwt, user) if jwt
  end
end
