# InstrumentCorrelation — how closely stocks/ETFs move together, and which pairs
# are effectively the same position.
#
# Correlations use WEEKLY returns over up to YEARS: European and US listings
# close hours apart, so daily returns understate how related they are. Pairs at
# or above DUPLICATE are flagged; for ETF pairs the look-through holdings overlap
# (Σ min(w_a, w_b) over their latest constituents) says whether they hold the
# same things or merely move alike.
class InstrumentCorrelation
  YEARS = 3
  MIN_WEEKS = 26
  DUPLICATE = 0.95
  HIGH = 0.85
  MAX_REFS = 12

  Item = Struct.new(:ref, :kind, :record, :name, :ticker, keyword_init: true)

  # refs: instrument refs; nil/empty = the portfolio's held instruments.
  def initialize(portfolio, refs: nil, history: YahooFinance::HistoryCache.new)
    @portfolio = portfolio
    @refs = Array(refs).map { |r| r.to_s.strip }.reject(&:blank?).uniq
    @history = history
  end

  def call
    items, unresolved = resolve
    return { status: "too_few", unresolved: unresolved, note: "need at least two instruments" } if items.size < 2

    closes = @history.closes(items.filter_map(&:ticker), from: Date.current - YEARS.years)
    weekly = items.to_h { |i| [ i.ticker, weekly_returns(closes[i.ticker] || {}) ] }
    priced = items.select { |i| i.ticker && weekly[i.ticker].size >= MIN_WEEKS }
    missing = (items - priced).map { |i| { ref: i.ref, name: i.name, status: "no_history" } }
    return { status: "too_few", unresolved: unresolved + missing, note: "not enough price history" } if priced.size < 2

    matrix = priced.map { |a| priced.map { |b| a.equal?(b) ? 1.0 : correlation(weekly[a.ticker], weekly[b.ticker]) } }
    pairs = priced.combination(2).filter_map do |a, b|
      c = matrix[priced.index(a)][priced.index(b)]
      next if c.nil?

      pair = { a: label(a), b: label(b), a_name: a.name, b_name: b.name, correlation: c.round(3),
               verdict: c >= DUPLICATE ? "near_duplicate" : (c >= HIGH ? "high" : "diversifying") }
      overlap = holdings_overlap(a, b)
      pair[:holdings_overlap] = overlap if overlap
      pair
    end.sort_by { |p| -p[:correlation] }

    {
      status: "ok",
      basis: "weekly returns, last #{YEARS} years",
      labels: priced.map { |i| label(i) },
      names: priced.map(&:name),
      matrix: matrix.map { |row| row.map { |v| v&.round(3) } },
      pairs: pairs,
      near_duplicates: pairs.select { |p| p[:verdict] == "near_duplicate" },
      unresolved: unresolved + missing
    }
  end

  private

  def resolve
    if @refs.empty?
      items = @portfolio.portfolio_entries.includes(:etf).map { |e| item(e.etf.ticker, "etf", e.etf) } +
              @portfolio.portfolio_asset_entries.includes(:asset).map { |e| item(e.asset.identifier, "asset", e.asset) }
      return [ items.uniq { |i| [ i.kind, i.record.id ] }, [] ]
    end

    unresolved = []
    items = @refs.first(MAX_REFS).filter_map do |ref|
      r = InstrumentResolver.resolve(ref)
      next item(ref, r.type, r.record) if r.status == :resolved

      unresolved << { ref: ref, status: r.status, candidates: InstrumentResolver.candidates_json(r) }
      nil
    end
    [ items.uniq { |i| [ i.kind, i.record.id ] }, unresolved ]
  end

  def item(ref, kind, record)
    ticker = kind == "etf" ? record.yahoo_ticker.presence : (record.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(record.identifier))
    Item.new(ref: ref, kind: kind, record: record, name: record.name, ticker: ticker)
  end

  def label(i) = i.kind == "etf" ? i.record.ticker : i.record.identifier.to_s.sub(/_.*/, "")

  # { [year, ISO week] => return } from daily closes (last close of each week).
  def weekly_returns(closes)
    by_week = closes.sort_by(&:first).group_by { |d, _| [ d.cwyear, d.cweek ] }.transform_values { |rows| rows.last.last }
    weeks = by_week.keys.sort
    weeks.each_cons(2).each_with_object({}) do |(w0, w1), h|
      p0 = by_week[w0]
      h[w1] = by_week[w1] / p0 - 1 if p0.to_f.positive?
    end
  end

  def correlation(ra, rb)
    common = ra.keys & rb.keys
    return nil if common.size < MIN_WEEKS

    xs = common.map { |k| ra[k] }
    ys = common.map { |k| rb[k] }
    mx = xs.sum / xs.size
    my = ys.sum / ys.size
    cov = xs.zip(ys).sum { |x, y| (x - mx) * (y - my) }
    sx = Math.sqrt(xs.sum { |x| (x - mx)**2 })
    sy = Math.sqrt(ys.sum { |y| (y - my)**2 })
    sx.zero? || sy.zero? ? nil : cov / (sx * sy)
  end

  def holdings_overlap(a, b)
    return nil unless a.kind == "etf" && b.kind == "etf"

    wa = latest_weights(a.record)
    wb = latest_weights(b.record)
    return nil if wa.empty? || wb.empty?

    (wa.keys & wb.keys).sum { |k| [ wa[k], wb[k] ].min }.round(3)
  end

  def latest_weights(etf)
    @weights ||= {}
    @weights[etf.id] ||= begin
      date = etf.holdings.maximum(:as_of_date)
      date ? etf.holdings.where(as_of_date: date).pluck(:asset_id, :weight).to_h { |id, w| [ id, w.to_f ] } : {}
    end
  end
end
