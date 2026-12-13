# InstrumentFinancials — one company's financial statements over time for the
# chat agent's get_financials tool: revenue, margins, EPS, cash flow, balance
# sheet, with growth/margins/CAGRs computed by the analytical service.
#
# Annual data comes from SEC EDGAR when the company files there (10+ years,
# official, split-adjusted per share), otherwise Yahoo (~4 years, global).
# Quarterly data is Yahoo only (~5 quarters).
class InstrumentFinancials
  FREQUENCIES = %w[annual quarterly].freeze
  SOURCES = %w[auto sec yahoo].freeze
  MAX_PERIODS = 15

  def initialize(ref, kind: "auto", frequency: "annual", periods: 5, source: "auto", client: AnalyticalClient)
    @ref = ref
    @kind = kind
    @frequency = FREQUENCIES.include?(frequency.to_s) ? frequency.to_s : "annual"
    @periods = periods.to_i.clamp(1, MAX_PERIODS)
    @source = SOURCES.include?(source.to_s) ? source.to_s : "auto"
    @client = client
  end

  def call
    result = InstrumentResolver.resolve(@ref, kind: @kind)
    unless result.status == :resolved
      return { ref: @ref, status: result.status, candidates: InstrumentResolver.candidates_json(result) }
    end

    record = result.record
    payload = InstrumentFundamentals.payload_for(result.type, record)
                                    .merge(name: record.name, frequency: @frequency,
                                           periods: @periods, source: @source)
    data = @client.financials(payload) || {}
    base = { ref: @ref, type: result.type, name: record.name, ticker: data["ticker"] }

    unless data["status"] == "ok"
      return base.merge(status: "no_data", reason: data["status"],
                        rate_limited: data["rate_limited"], notes: data["notes"])
    end

    base.merge(
      status: "resolved",
      reported_name: data["name"],
      source: data["source"],
      currency: data["currency"],
      frequency: data["frequency"],
      periods: data["periods"],
      ratios: data["ratios"],
      summary: data["summary"],
      earnings: data["earnings"],
      notes: data["notes"]
    )
  end
end
