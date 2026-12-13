# InstrumentComparison — 2-5 stocks/ETFs side by side for the chat agent's
# compare_instruments tool: current fundamentals (one parallel analytical call)
# plus performance over ONE shared window, and a chart series with every
# instrument rebased to 0% at the common start date.
#
# Returns are in each listing's own currency (price performance, not FX-adjusted).
class InstrumentComparison
  MIN_REFS = 2
  MAX_REFS = 5
  MAX_CHART_POINTS = 400
  PERF_KEYS = %i[return_pct annualized_return annualized_volatility max_drawdown
                 first_date last_date start_price end_price].freeze

  def initialize(refs, from: 1.year.ago.to_date, to: Date.current,
                 client: AnalyticalClient, price_client: YahooFinance::Client.new)
    @refs = Array(refs).map { |r| r.to_s.strip }.reject(&:blank?).uniq
    raise ArgumentError, "compare #{MIN_REFS}-#{MAX_REFS} instruments (got #{@refs.size})" unless
      @refs.size.between?(MIN_REFS, MAX_REFS)

    @from = from
    @to = to
    @client = client
    @price_client = price_client
  end

  def call
    resolved, unresolved = resolve_all
    fundamentals = fetch_fundamentals(resolved)

    instruments = resolved.each_with_index.map do |(ref, res), i|
      perf = InstrumentPerformance.new(ref, kind: res.type, from: @from, to: @to, client: @price_client).call
      { ref: ref, type: res.type, name: res.record.name,
        ticker: perf[:ticker], series: perf[:series] || [],
        performance: perf[:status] == "resolved" ? perf.slice(*PERF_KEYS) : nil,
        fundamentals_status: fundamentals[i]&.dig("status"),
        fundamentals: fundamentals[i]&.dig("fundamentals"),
        profile: fundamentals[i]&.dig("profile")&.compact,
        fundamentals_as_of: fundamentals[i]&.dig("as_of") }
    end

    common_start = instruments.filter_map { |x| x[:series].first&.dig(:date) }.max
    chart = rebased_chart(instruments, common_start)
    instruments.each do |x|
      x[:return_common_window] = chart[:final_returns][x[:ref]]
      x.delete(:series)
    end

    {
      status: instruments.any? ? "resolved" : "unknown",
      from: @from.to_s, to: @to.to_s, common_start: common_start,
      note: "Returns are price performance in each listing's own currency.",
      instruments: instruments,
      unresolved: unresolved,
      chart: { keys: instruments.map { |x| { key: x[:ref], name: x[:name], ticker: x[:ticker] } },
               points: chart[:points] }
    }
  end

  private

  def resolve_all
    resolved, unresolved = [], []
    @refs.each do |ref|
      res = InstrumentResolver.resolve(ref)
      if res.status == :resolved
        resolved << [ ref, res ]
      else
        unresolved << { ref: ref, status: res.status, candidates: InstrumentResolver.candidates_json(res) }
      end
    end
    [ resolved, unresolved ]
  end

  # One batched call; a down analytical service degrades to price-only rows.
  def fetch_fundamentals(resolved)
    return [] if resolved.empty?

    payloads = resolved.map { |_, res| InstrumentFundamentals.payload_for(res.type, res.record) }
    Array(@client.instruments_fundamentals(payloads)&.dig("results"))
  rescue AnalyticalClient::Error => e
    Rails.logger.warn("[InstrumentComparison] fundamentals unavailable: #{e.message}")
    []
  end

  # Union of dates, forward-filled, each instrument as return since common_start.
  def rebased_chart(instruments, common_start)
    return { points: [], final_returns: {} } unless common_start

    by_ref = instruments.to_h do |x|
      pts = x[:series].select { |p| p[:date] >= common_start }
      base = pts.first&.dig(:price).to_f
      [ x[:ref], base.positive? ? pts.to_h { |p| [ p[:date], p[:price].to_f / base - 1 ] } : {} ]
    end

    last = {}
    points = by_ref.values.flat_map(&:keys).uniq.sort.map do |date|
      row = { date: date }
      by_ref.each do |ref, values|
        last[ref] = values[date].round(6) if values.key?(date)
        row[ref] = last[ref]
      end
      row
    end

    step = (points.size.to_f / MAX_CHART_POINTS).ceil
    thinned = step > 1 ? points.each_slice(step).map(&:first) + [ points.last ] : points
    { points: thinned.uniq, final_returns: last }
  end
end
