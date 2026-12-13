# PositionMutator — applies buy / sell / resize / replace mutations to an
# in-memory position set (no DB writes). Shared by ScenarioEvaluator (position
# what-ifs) and MarketShockEvaluator (so a shock can run on an already-adjusted
# portfolio). Resolution is reported per mutation (resolved / ambiguous / unknown
# / not_held) so the caller can ask the user to clarify rather than guess.
#
# Funding convention: mutations are independent edits — a buy adds value, a sell
# removes it, so the total floats. `replace` is the equal-value swap.
class PositionMutator
  MAX_CANDIDATES = 5

  # A virtual ETF holding — mirrors PortfolioEntry's value semantics, no
  # persistence. `price` is frozen at build time (the real entry's price, or the
  # instrument's current price for a fresh buy).
  class EtfPosition
    attr_reader :etf, :shares, :price

    def initialize(etf:, shares:, price: nil)
      @etf = etf
      @shares = shares.to_f
      @price = (price || etf.price_usd || 1.0).to_f
    end

    def etf_id = etf.id
    def current_value = shares * price
    def with_shares(new_shares) = self.class.new(etf: etf, shares: new_shares, price: price)
  end

  # A virtual direct-asset holding.
  class AssetPosition
    attr_reader :asset, :shares, :price

    def initialize(asset:, shares:, price: nil)
      @asset = asset
      @shares = shares.to_f
      @price = (price || asset.price_usd || 1.0).to_f
    end

    def asset_id = asset.id
    def current_value = shares * price
    def with_shares(new_shares) = self.class.new(asset: asset, shares: new_shares, price: price)
  end

  attr_reader :etf_positions, :asset_positions, :resolution

  def initialize(etf_positions, asset_positions)
    @etf_positions = etf_positions.dup
    @asset_positions = asset_positions.dup
    @resolution = []
  end

  # Apply every mutation, returning self (so callers read etf_positions etc.).
  def apply_all(mutations)
    Array(mutations).each { |m| apply(m.respond_to?(:to_unsafe_h) ? m.to_unsafe_h : m) }
    self
  end

  private

  def apply(mutation)
    m = mutation.transform_keys(&:to_sym)
    case m[:action].to_s
    when "buy"            then apply_buy(m)
    when "sell", "reduce" then apply_sell(m)
    when "resize"         then apply_resize(m)
    when "replace"        then apply_replace(m)
    else log(m[:action].to_s, m[:ref], :invalid, detail: "unknown action #{m[:action].inspect}")
    end
  end

  def apply_buy(m)
    resolved = resolve!(m[:ref], m[:kind], action: "buy")
    return unless resolved

    kind, record = resolved
    record = LivePrice.ensure!(record)
    shares = quantity(m, price_of(record))
    return log("buy", m[:ref], :invalid, detail: "buy needs `shares` or `value`") if shares.nil?

    upsert(kind, record, shares)
    log("buy", m[:ref], :resolved, detail: "+#{shares.round(4)} shares of #{label(kind, record)}")
  end

  def apply_sell(m)
    resolved = resolve!(m[:ref], m[:kind], action: "sell")
    return unless resolved

    kind, record = resolved
    status = reduce_position(kind, record,
                             by: m[:shares]&.to_f, fraction: m[:fraction]&.to_f, all: truthy(m[:all]))
    if status == :not_held
      log("sell", m[:ref], :not_held, detail: "#{label(kind, record)} is not held")
    else
      log("sell", m[:ref], :resolved, detail: "reduced #{label(kind, record)}")
    end
  end

  def apply_resize(m)
    resolved = resolve!(m[:ref], m[:kind], action: "resize")
    return unless resolved

    kind, record = resolved
    target = target_shares(m, price_of(record))
    return log("resize", m[:ref], :invalid, detail: "resize needs `to_shares`, `to_value`, or `to_weight`") if target.nil?

    set_position(kind, record, target)
    log("resize", m[:ref], :resolved, detail: "set #{label(kind, record)} to #{target.round(4)} shares")
  end

  def apply_replace(m)
    from_resolved = resolve!(m[:from_ref], m[:kind], action: "replace", ref_key: :from_ref)
    return unless from_resolved

    to_resolved = resolve!(m[:to_ref], m[:kind], action: "replace", ref_key: :to_ref)
    return unless to_resolved

    from_kind, from = from_resolved
    to_kind, to     = to_resolved
    freed = held_value(from_kind, from)
    if freed.zero?
      log("replace", m[:from_ref], :not_held, detail: "#{label(from_kind, from)} is not held")
      return
    end

    reduce_position(from_kind, from, all: true)
    upsert(to_kind, to, freed / price_of(to))
    log("replace", "#{m[:from_ref]}→#{m[:to_ref]}", :resolved,
        detail: "swapped #{label(from_kind, from)} for #{label(to_kind, to)} (#{freed.round(2)})")
  end

  # ---- position-set helpers ----

  def positions_for(kind) = kind == "etf" ? @etf_positions : @asset_positions
  def position_id(kind, pos) = kind == "etf" ? pos.etf_id : pos.asset_id

  def build_position(kind, record, shares)
    kind == "etf" ? EtfPosition.new(etf: record, shares: shares) : AssetPosition.new(asset: record, shares: shares)
  end

  def upsert(kind, record, add_shares)
    arr = positions_for(kind)
    idx = arr.index { |p| position_id(kind, p) == record.id }
    if idx
      arr[idx] = arr[idx].with_shares(arr[idx].shares + add_shares)
    else
      arr << build_position(kind, record, add_shares)
    end
  end

  def reduce_position(kind, record, by: nil, fraction: nil, all: false)
    arr = positions_for(kind)
    idx = arr.index { |p| position_id(kind, p) == record.id }
    return :not_held unless idx

    pos = arr[idx]
    new_shares = if all then 0.0
    elsif fraction then pos.shares * (1 - fraction)
    elsif by then pos.shares - by
    else pos.shares
    end
    new_shares = 0.0 if new_shares.negative?
    new_shares.zero? ? arr.delete_at(idx) : (arr[idx] = pos.with_shares(new_shares))
    :ok
  end

  def set_position(kind, record, shares)
    shares = 0.0 if shares.negative?
    arr = positions_for(kind)
    idx = arr.index { |p| position_id(kind, p) == record.id }
    if idx
      shares.zero? ? arr.delete_at(idx) : (arr[idx] = arr[idx].with_shares(shares))
    elsif shares.positive?
      arr << build_position(kind, record, shares)
    end
  end

  def held_value(kind, record)
    positions_for(kind).select { |p| position_id(kind, p) == record.id }.sum(&:current_value)
  end

  def running_total = @etf_positions.sum(&:current_value) + @asset_positions.sum(&:current_value)

  # ---- quantities ----

  def quantity(m, price)
    return m[:shares].to_f if m[:shares]
    return m[:value].to_f / nonzero(price) if m[:value]

    nil
  end

  def target_shares(m, price)
    return m[:to_shares].to_f if m[:to_shares]
    return m[:to_value].to_f / nonzero(price) if m[:to_value]
    return m[:to_weight].to_f * running_total / nonzero(price) if m[:to_weight]

    nil
  end

  # ---- resolution ----

  def resolve!(ref, kind_hint, action:, ref_key: :ref)
    ref = ref.to_s.strip
    return (log(action, ref, :invalid, detail: "missing #{ref_key}") and nil) if ref.blank?

    kinds = kind_hint.present? ? [ kind_hint.to_s ] : %w[etf asset]
    kinds.each do |kind|
      matches = (kind == "etf" ? match_etfs(ref) : match_assets(ref))
      next if matches.empty?

      return [ kind, matches.first ] if matches.size == 1

      log(action, ref, :ambiguous, candidates: matches.first(MAX_CANDIDATES).map { |r| candidate(kind, r) })
      return nil
    end

    log(action, ref, :unknown, detail: "no instrument matched #{ref.inspect}")
    nil
  end

  def match_etfs(ref)
    exact = Etf.where("LOWER(ticker) = ?", ref.downcase).to_a
    exact.any? ? exact : Etf.where("name ILIKE ?", "%#{ref}%").limit(MAX_CANDIDATES + 1).to_a
  end

  def match_assets(ref)
    exact = Asset.where("LOWER(identifier) = ?", ref.downcase).to_a
    exact.any? ? exact : Asset.where("name ILIKE ?", "%#{ref}%").limit(MAX_CANDIDATES + 1).to_a
  end

  # ---- small helpers ----

  def price_of(record) = nonzero(record.price_usd.to_f)
  def nonzero(value) = value.to_f.zero? ? 1.0 : value.to_f
  def truthy(value) = [ true, "true", 1, "1" ].include?(value)
  def label(kind, record) = kind == "etf" ? "#{record.ticker} (#{record.name})" : "#{record.name} (#{record.identifier})"

  def candidate(kind, record)
    if kind == "etf"
      { kind: kind, ticker: record.ticker, name: record.name }
    else
      { kind: kind, identifier: record.identifier, name: record.name }
    end
  end

  def log(action, ref, status, detail: nil, candidates: nil)
    entry = { action: action, ref: ref, status: status }
    entry[:detail] = detail if detail
    entry[:candidates] = candidates if candidates
    @resolution << entry
    nil
  end
end
