# InstrumentFundamentals — current valuation multiples + quote context for a
# single stock or ETF (the chat agent's get_fundamentals tool).
#
# Resolves the ref like InstrumentPerformance, then asks the analytical service,
# which fetches live from Yahoo (refreshing the shared fundamentals cache) and
# falls back to the cached row when Yahoo is rate-limited. Point-in-time values:
# Yahoo has no free history of P/E, so `as_of` says when they were taken.
class InstrumentFundamentals
  def initialize(ref, kind: "auto", client: AnalyticalClient)
    @ref = ref
    @kind = kind
    @client = client
  end

  def call
    result = InstrumentResolver.resolve(@ref, kind: @kind)
    unless result.status == :resolved
      return { ref: @ref, status: result.status, candidates: InstrumentResolver.candidates_json(result) }
    end

    record = result.record
    data = @client.instrument_fundamentals(self.class.payload_for(result.type, record)) || {}
    base = { ref: @ref, type: result.type, name: record.name, ticker: data["ticker"] }
    base[:sector] = record.industry if result.type == "asset" && record.industry.present?
    base[:country] = record.country if result.type == "asset" && record.country.present?

    return base.merge(status: "no_data", reason: data["status"], rate_limited: data["rate_limited"]) unless data["status"] == "ok"

    base.merge(
      status: "resolved",
      source: data["source"],
      as_of: data["as_of"],
      fundamentals: data["fundamentals"] || {},
      profile: (data["profile"] || {}).compact
    )
  end

  # Analytical-service identity of a resolved instrument (shared with the
  # financials and comparison reads).
  def self.payload_for(type, record)
    if type == "etf"
      { identifier: record.ticker, security_type: "etf",
        yahoo_ticker: record.yahoo_ticker.presence || record.ticker }
    else
      # No yahoo_ticker yet: the analytical resolver maps the identifier
      # (asset_identifier_mappings, then ticker patterns like MTX_DE -> MTX.DE).
      { identifier: record.identifier, security_type: record.asset_type.presence || "equity",
        yahoo_ticker: record.yahoo_ticker.presence }
    end
  end
end
