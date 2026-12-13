# Shared helpers for the AI chat endpoints (blocking PortfoliosController#chat and
# streaming ChatStreamController#create): question/history parsing, the condensed
# snapshot, and the display-currency resolution. Keeps one source of truth for the
# payload sent to the AI service.
module AiChat
  extend ActiveSupport::Concern

  private

  def chat_question
    params[:question].to_s.strip
  end

  # Prior turns, sanitized to {role, content[, context]} text. Charts are never
  # sent back; an assistant turn's `context` (the compact tool-data digest the AI
  # service returned with it) is, so follow-ups can reuse its figures.
  CONTEXT_MAX_CHARS = 6000

  def chat_history
    Array(params[:history]).filter_map do |m|
      role = m[:role].to_s
      content = m[:content].to_s
      next unless %w[user assistant].include?(role) && content.present?

      turn = { role: role, content: content }
      context = m[:context].to_s
      turn[:context] = context[0, CONTEXT_MAX_CHARS] if role == "assistant" && context.present?
      turn
    end
  end

  def chat_payload(portfolio)
    currency, rate = display_currency_and_rate
    {
      question:     chat_question,
      snapshot:     PortfolioSnapshot.new(portfolio).to_ai_context(currency: currency, rate: rate),
      history:      chat_history,
      portfolio_id: portfolio.id,
      currency:     currency,
      # What Aumora remembers about the owner (goals, risk tolerance, …).
      # Never in the demo portfolio: a demo must not reveal the owner's goals.
      household:    portfolio.demo? ? nil : current_user.household_memory.presence
    }
  end

  # Yields an Authorization header carrying a freshly minted JWT for current_user,
  # which the AI service uses to read Core back as that user (tool callbacks).
  # We deliberately don't forward the browser's own header: the browser may be
  # authenticated by session cookie while its stored JWT has long expired, and the
  # AI service has no cookie — forwarding the stale token 401s every tool call.
  # The token is revoked once the turn finishes, so it is effectively single-use.
  def with_ai_service_auth
    token, payload = Warden::JWTAuth::UserEncoder.new.call(current_user, :user, nil)
    yield "Bearer #{token}"
  ensure
    JwtDenylist.revoke_jwt(payload, current_user) if payload
  end

  # [display_currency, usd->currency rate]. Falls back to USD when the currency is
  # unknown or has no rate, so money is presented in the user's selected currency.
  def display_currency_and_rate
    base = PortfolioSnapshot::BASE_CURRENCY
    currency = params[:currency].to_s.presence&.upcase || base
    return [ base, 1.0 ] if currency == base

    rate = ExchangeRate.current_rate(currency)&.to_f
    rate ? [ currency, rate ] : [ base, 1.0 ]
  end
end
