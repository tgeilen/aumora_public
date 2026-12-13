# EtfTopHoldings — an ETF's largest constituents at its latest holdings date.
# Resolves a ref to an Etf and returns the top-N holdings by weight.
class EtfTopHoldings
  def initialize(ref, limit: 20)
    @ref = ref
    @limit = limit.to_i.clamp(1, 100)
  end

  def call
    result = InstrumentResolver.resolve(@ref, kind: "etf")
    unless result.status == :resolved
      return { ref: @ref, status: result.status, candidates: InstrumentResolver.candidates_json(result) }
    end

    etf  = result.record
    date = etf.holdings.maximum(:as_of_date)
    rows = date ? etf.holdings.by_date(date).includes(:asset) : []
    top  = rows.sort_by { |h| -h.weight.to_f }.first(@limit)

    {
      ref: @ref, status: "resolved", ticker: etf.ticker, name: etf.name, as_of: date&.to_s,
      total_holdings: rows.size,
      holdings: top.map do |h|
        { identifier: h.asset.identifier, name: h.asset.name,
          weight: h.weight.to_f.round(6), sector: h.asset.industry, country: h.asset.country }
      end
    }
  end
end
