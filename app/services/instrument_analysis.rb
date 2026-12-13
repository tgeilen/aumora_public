# InstrumentAnalysis — AI-written read of a stock comparison. The engine
# computes everything (comparison + insights); the AI service only narrates the
# condensed facts, so every number in the text traces back to the page.
class InstrumentAnalysis
  CACHE_TTL = 12.hours

  def initialize(refs, from:, ai_client: AiClient, client: AnalyticalClient, price_client: nil)
    @refs = Array(refs).map { |r| r.to_s.strip }.reject(&:blank?).uniq
    raise ArgumentError, "analyze 1-#{InstrumentInsights::MAX_REFS} instruments (got #{@refs.size})" unless
      @refs.size.between?(1, InstrumentInsights::MAX_REFS)

    @from = from
    @ai_client = ai_client
    @client = client
    @price_client = price_client
  end

  # cached_only: answer only from the cache, never calling the AI (the public
  # demo) — { status: "demo" } when nothing is cached.
  def call(cached_only: false)
    key = [ "instrument_analysis:v2", @refs.sort.join(","), @from.to_s, Date.current ]
    cached = Rails.cache.read(key)
    return cached if cached
    return { status: "demo" } if cached_only

    result, complete = compute
    Rails.cache.write(key, result, expires_in: CACHE_TTL) if complete && result[:status] == "ok"
    result
  end

  private

  def compute
    comparison = if @refs.size >= 2
      InstrumentComparison.new(@refs, from: @from, client: @client,
                                      price_client: @price_client || YahooFinance::Client.new).call
    end
    insights = InstrumentInsights.new(@refs, client: @client).call
    facts = self.class.facts(comparison, insights)
    return [ { status: "no_data" }, false ] if facts[:instruments].empty?

    response = @ai_client.analyze({ facts: facts })
    [ { status: "ok", text: response["text"], model: response["model"], generated_at: Time.current.iso8601,
        facts_as_of: Date.current.to_s }, InstrumentInsights.complete?(insights) ]
  end

  # Condensed, model-friendly facts: only computed numbers, no chart series.
  def self.facts(comparison, insights)
    perf = Array(comparison&.dig(:instruments)).index_by { |x| x[:ref] }
    instruments = Array(insights[:instruments]).map do |x|
      p = perf[x[:ref]] || {}
      {
        ref: x[:ref], name: x[:name], ticker: x[:ticker], type: x[:type],
        sector: x[:sector], industry: x[:industry],
        insights_status: x[:status],
        current: x[:current]&.compact,
        price_performance: p[:performance]&.slice(:annualized_return, :annualized_volatility, :max_drawdown)
                            &.merge(return_common_window: p[:return_common_window]),
        valuation_vs_own_history: x.dig(:valuation, "stats"),
        valuation_basis: x.dig(:valuation, "basis"),
        developments: Array(x[:developments]).map { |d| d.slice("tone", "title", "detail") },
        sector_percentiles: peer_summary(x[:peers]),
        financials_source: x[:financials_source],
        notes: x[:notes]
      }.compact
    end
    {
      comparison_window: comparison && { from: comparison[:common_start], to: comparison[:to] },
      instruments: instruments
    }
  end

  def self.peer_summary(peers)
    return nil unless peers

    {
      group: peers["group"], group_name: peers["group"] == "industry" ? peers["industry"] : peers["sector"],
      group_size: peers["group_size"],
      metrics: (peers["metrics"] || {}).transform_values { |m| m.slice("value", "median", "percentile") }
    }
  end
end
