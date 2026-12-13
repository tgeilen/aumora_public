# PortfolioChangePlanner — turns the chat agent's requested position edits into
# concrete, reviewable operations on the real portfolio (no DB writes).
#
# Requested changes (amounts in the display currency):
#   buy    ref, shares | value, [price], [purchase_date]  — add to / open a position;
#          price defaults to the current price, the cost basis is averaged in
#   sell   ref, shares | fraction | all                   — reduce / close a position
#   set    ref, to_shares | to_value                      — correct the share count
#   edit   ref, [price], [purchase_date]                  — fix the cost basis / date
#   remove ref                                            — delete the position
#
# Refs resolve against held positions first (ticker, Yahoo ticker, ISIN, name),
# then the instrument universe for buys. Anything ambiguous or unknown comes
# back as an issue for the agent to clarify; operations are only produced when
# every change resolved. Several changes to one instrument are folded into one
# operation. Monetary fields on operations are USD (like the rest of the API).
class PortfolioChangePlanner
  MAX_CANDIDATES = 5
  ACTIONS = %w[buy sell set edit remove].freeze

  Result = Struct.new(:operations, :issues, keyword_init: true) do
    def ok? = issues.empty? && operations.any?
  end

  # rate: USD -> display currency (as ExchangeRate.current_rate)
  def initialize(portfolio, changes, rate: 1.0)
    @portfolio = portfolio
    @changes = Array(changes).map { |c| (c.respond_to?(:to_unsafe_h) ? c.to_unsafe_h : c.to_h).symbolize_keys }
    @rate = rate.to_f.positive? ? rate.to_f : 1.0
    @issues = []
    @state = {} # [kind, instrument_id] => working position
  end

  def call
    @changes.each { |c| apply(c) }
    operations = @state.values.filter_map { |pos| operation(pos) }
    Result.new(operations: operations, issues: @issues)
  end

  private

  def apply(c)
    action = c[:action].to_s
    return issue(c, :invalid, "unknown action #{action.inspect}") unless ACTIONS.include?(action)

    pos = resolve(c, allow_new: action == "buy")
    return unless pos

    case action
    when "buy"    then buy(pos, c)
    when "sell"   then sell(pos, c)
    when "set"    then set(pos, c)
    when "edit"   then edit(pos, c)
    when "remove" then pos[:shares] = 0.0
    end
  end

  def buy(pos, c)
    price = usd(c[:price]) || pos[:price]
    shares = c[:shares].present? ? c[:shares].to_f : (usd(c[:value]) && price.positive? ? usd(c[:value]) / price : nil)
    return issue(c, :invalid, "buy needs a positive `shares` or `value`") unless shares&.positive?

    old_cost = pos[:shares] * (pos[:purchase_price] || pos[:price])
    pos[:purchase_price] = (old_cost + shares * price) / (pos[:shares] + shares)
    # A new position starts on the buy date; adding to one keeps its first date
    # (the performance series starts there), moving it earlier only if given.
    bought = date(c[:purchase_date])
    pos[:purchase_date] =
      if pos[:shares].zero? && pos[:purchase_date].nil? then bought || Date.current
      elsif bought && pos[:purchase_date] then [ bought, pos[:purchase_date] ].min
      else pos[:purchase_date]
      end
    pos[:shares] += shares
  end

  def sell(pos, c)
    return issue(c, :not_held, "#{pos[:name]} is not held") unless pos[:shares].positive?

    remaining =
      if truthy(c[:all]) then 0.0
      elsif c[:fraction].present? then pos[:shares] * (1 - c[:fraction].to_f.clamp(0, 1))
      elsif c[:shares].present? then pos[:shares] - c[:shares].to_f
      end
    return issue(c, :invalid, "sell needs `shares`, `fraction`, or `all`") if remaining.nil?
    return issue(c, :invalid, "cannot sell more than the #{fmt(pos[:shares])} shares held") if remaining < -1e-9

    pos[:shares] = remaining.clamp(0.0, Float::INFINITY)
  end

  def set(pos, c)
    target = c[:to_shares].present? ? c[:to_shares].to_f : (usd(c[:to_value]) && pos[:price].positive? ? usd(c[:to_value]) / pos[:price] : nil)
    return issue(c, :invalid, "set needs `to_shares` or `to_value`") if target.nil? || target.negative?

    pos[:purchase_price] ||= pos[:price] if target.positive?
    pos[:purchase_date] ||= Date.current if target.positive?
    pos[:shares] = target
  end

  def edit(pos, c)
    return issue(c, :not_held, "#{pos[:name]} is not held") unless pos[:shares].positive?
    return issue(c, :invalid, "edit needs `price` or `purchase_date`") if c[:price].blank? && c[:purchase_date].blank?

    pos[:purchase_price] = usd(c[:price]) if c[:price].present?
    pos[:purchase_date] = date(c[:purchase_date]) if c[:purchase_date].present?
  end

  def operation(pos)
    before = pos[:before]
    after_shares = pos[:shares].round(6)
    op =
      if before.nil? then after_shares.positive? ? "create" : nil
      elsif after_shares.zero? then "delete"
      elsif changed?(before, pos) then "update"
      end
    return nil unless op

    {
      op: op, kind: pos[:kind], instrument_id: pos[:record].id, entry_id: pos[:entry_id],
      name: pos[:name], ticker: pos[:ticker], price: pos[:price].round(6),
      shares_before: before ? before[:shares] : 0.0, shares_after: after_shares,
      purchase_price_before: before&.dig(:purchase_price), purchase_price_after: op == "delete" ? nil : pos[:purchase_price]&.round(6),
      purchase_date_before: before&.dig(:purchase_date)&.to_s, purchase_date_after: op == "delete" ? nil : pos[:purchase_date]&.to_s,
      value_before: ((before ? before[:shares] : 0.0) * pos[:price]).round(2), value_after: (after_shares * pos[:price]).round(2)
    }
  end

  def changed?(before, pos)
    (before[:shares] - pos[:shares]).abs > 1e-6 ||
      (before[:purchase_price].to_f - pos[:purchase_price].to_f).abs > 1e-6 ||
      before[:purchase_date] != pos[:purchase_date]
  end

  # ---- resolution ----

  def resolve(c, allow_new:)
    ref = c[:ref].to_s.strip
    return issue(c, :invalid, "missing `ref`") && nil if ref.blank?

    kinds = %w[etf asset].include?(c[:kind].to_s) ? [ c[:kind].to_s ] : %w[etf asset]
    held = held_entries(kinds).select { |kind, e| held_match?(kind, e, ref) }
    held = narrow_exact(held, ref) { |kind, e| identifiers(kind, record_of(kind, e)) }
    return position_for(*held.first) if held.size == 1
    return ambiguous(c, held.map { |kind, e| [ kind, record_of(kind, e) ] }) if held.size > 1

    return issue(c, :not_held, "no held position matches #{ref.inspect}") && nil unless allow_new

    found = kinds.flat_map { |kind| universe_matches(kind, ref).map { |r| [ kind, r ] } }
    found = narrow_exact(found, ref) { |kind, r| identifiers(kind, r) }
    if found.size == 1
      kind, record = found.first
      held_entry = held_entries([ kind ]).find { |_, e| record_of(kind, e).id == record.id }&.last
      return held_entry ? position_for(kind, held_entry) : position_for(kind, record, entry: nil)
    end
    return ambiguous(c, found) if found.size > 1

    issue(c, :unknown, "no stock or ETF matched #{ref.inspect}")
    nil
  end

  def held_entries(kinds)
    @held ||= @portfolio.portfolio_entries.includes(:etf).map { |e| [ "etf", e ] } +
              @portfolio.portfolio_asset_entries.includes(:asset).map { |e| [ "asset", e ] }
    @held.select { |kind, _| kinds.include?(kind) }
  end

  def record_of(kind, entry) = kind == "etf" ? entry.etf : entry.asset

  def identifiers(kind, r)
    ids = kind == "etf" ? [ r.ticker, r.yahoo_ticker, r.metadata&.dig("isin") ] : [ r.identifier, r.yahoo_ticker, r.isin ]
    ids.compact.map { |s| s.to_s.downcase }
  end

  def held_match?(kind, entry, ref)
    r = record_of(kind, entry)
    q = ref.downcase
    identifiers(kind, r).any? { |id| id == q || id.split(".").first == q } || r.name.to_s.downcase.include?(q)
  end

  # Prefer exact identifier hits over loose name hits when both are present.
  def narrow_exact(rows, ref)
    q = ref.downcase
    exact = rows.select { |row| yield(*row).include?(q) }
    exact.any? ? exact : rows
  end

  def universe_matches(kind, ref)
    model, id_col = kind == "etf" ? [ Etf, "ticker" ] : [ Asset, "identifier" ]
    exact = model.where("LOWER(#{id_col}) = :q OR LOWER(yahoo_ticker) = :q", q: ref.downcase)
    exact = exact.or(Asset.where("LOWER(isin) = ?", ref.downcase)) if kind == "asset"
    exact = exact.or(Etf.where("LOWER(metadata->>'isin') = ?", ref.downcase)) if kind == "etf"
    rows = exact.limit(MAX_CANDIDATES + 1).to_a
    rows.any? ? rows : model.where("name ILIKE ?", "%#{ActiveRecord::Base.sanitize_sql_like(ref)}%").limit(MAX_CANDIDATES + 1).to_a
  end

  def position_for(kind, entry_or_record, entry: :given)
    entry = entry_or_record if entry == :given
    record = LivePrice.ensure!(entry ? record_of(kind, entry) : entry_or_record)
    key = [ kind, record.id ]
    @state[key] ||= begin
      before = entry && { shares: entry.shares.to_f, purchase_price: entry.purchase_price&.to_f, purchase_date: entry.purchase_date }
      { kind: kind, record: record, entry_id: entry&.id, before: before,
        name: record.name, ticker: kind == "etf" ? record.ticker : record.identifier,
        price: (record.price_usd || entry&.purchase_price || 0).to_f,
        shares: before ? before[:shares] : 0.0,
        purchase_price: before&.dig(:purchase_price), purchase_date: before&.dig(:purchase_date) }
    end
  end

  def ambiguous(c, rows)
    candidates = rows.first(MAX_CANDIDATES).map do |kind, r|
      { kind: kind, ticker: kind == "etf" ? r.ticker : r.identifier, name: r.name }
    end
    issue(c, :ambiguous, "#{c[:ref].inspect} matches several instruments", candidates: candidates)
    nil
  end

  # ---- helpers ----

  def usd(amount) = amount.present? ? amount.to_f / @rate : nil
  def truthy(v) = [ true, "true", 1, "1" ].include?(v)
  def fmt(v) = v.round(4).to_s

  def date(value)
    value.present? ? Date.parse(value.to_s) : nil
  rescue Date::Error
    nil
  end

  def issue(c, status, detail, candidates: nil)
    row = { action: c[:action], ref: c[:ref], status: status, detail: detail }
    row[:candidates] = candidates if candidates
    @issues << row
    nil
  end
end
