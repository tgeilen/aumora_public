# PortfolioValuation — look-through blended valuation (P/E, P/B, yield, ...)
# computed by the analytical service from the snapshot's securities.
#
# Cached per composition + ETF holdings (6h): the enrichment of ~1,800
# securities takes seconds, and the blended multiples move slowly.
class PortfolioValuation
  TTL = 6.hours

  def self.cached(portfolio, force: false)
    PortfolioCache.new(portfolio).fetch(:valuation, depends_on: %i[composition holdings], ttl: TTL, force: force) do
      new(portfolio).call
    end
  end

  def initialize(portfolio)
    @portfolio = portfolio
  end

  def call
    securities = PortfolioSnapshot.new(@portfolio).to_h
                   .dig(:look_through, :securities)
                   .map { |s| s.slice(:identifier, :name, :security_type, :sector, :weight, :value) }
    AnalyticalClient.valuation(securities)
  end
end
