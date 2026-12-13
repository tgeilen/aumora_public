# Thin client for the Python analytical service (ROADMAP.md M2).
#
# Core posts the look-through securities from a PortfolioSnapshot; the analytical
# service enriches them (Yahoo) and returns computed metrics. Reached by service
# name on the Coolify network in production; localhost in development.
class AnalyticalClient
  include HTTParty

  base_uri ENV.fetch("ANALYTICAL_SERVICE_URL", "http://localhost:8000")
  default_timeout 30

  class Error < StandardError; end

  def self.valuation(securities) = new.valuation(securities)
  def self.risk(payload) = new.risk(payload)
  def self.projection(payload) = new.projection(payload)
  def self.refresh_fundamentals(tickers, passes: 3) = new.refresh_fundamentals(tickers, passes:)
  def self.resolve_names(assets, min_score: 0.75) = new.resolve_names(assets, min_score:)
  def self.instrument_fundamentals(payload) = new.instrument_fundamentals(payload)
  def self.instruments_fundamentals(payloads) = new.instruments_fundamentals(payloads)
  def self.financials(payload) = new.financials(payload)
  def self.insights(payloads) = new.insights(payloads)
  def self.health = new.health

  def valuation(securities)
    post("/metrics/valuation", { securities: securities })
  end

  # payload is the full risk request (positions + benchmark series + params),
  # assembled by PortfolioRiskAssembler. Allow generous time for the live price
  # fetches on a cold cache.
  def risk(payload)
    post("/metrics/risk", payload, timeout: 60)
  end

  # Monte Carlo wealth projection — pure numpy, fast.
  def projection(payload)
    post("/metrics/projection", payload, timeout: 30)
  end

  def resolve_names(assets, min_score: 0.75)
    # ~15 assets/batch × 1.5s delay; allow 30 min for a full portfolio universe
    post("/enrichment/resolve_names", { assets: assets, min_score: min_score }, timeout: 1800)
  end

  def refresh_fundamentals(securities, passes: 3)
    # 25-ticker batches × 4s delay + 15s between passes; allow 20 min total
    timeout = 1200
    post("/enrichment/refresh", { securities: securities, passes: passes }, timeout: timeout)
  end

  # Liveness ping — used by `rails analytical:health` to verify connectivity.
  # One stock/ETF's live fundamentals for the agent: {identifier, security_type, yahoo_ticker}.
  def instrument_fundamentals(payload)
    post("/enrichment/instrument", payload, timeout: 30)
  end

  # Several instruments at once (stock comparison), fetched in parallel upstream.
  def instruments_fundamentals(payloads)
    post("/enrichment/instruments", { instruments: payloads }, timeout: 45)
  end

  # Normalized statements + derived margins/growth for one company.
  # payload: {identifier, name, security_type, yahoo_ticker, frequency, periods, source}
  def financials(payload)
    post("/financials", payload, timeout: 45)
  end

  # Valuation vs. own history, developments and sector percentiles for 1-5
  # stocks (each needs financials + monthly prices, fetched in parallel).
  def insights(payloads)
    post("/insights", { instruments: payloads }, timeout: 90)
  end

  def health
    get("/health")
  end

  private

  def get(path)
    handle { self.class.get(path) }
  end

  def post(path, payload, timeout: nil)
    handle do
      opts = { body: payload.to_json, headers: { "Content-Type" => "application/json" } }
      opts[:timeout] = timeout if timeout
      self.class.post(path, **opts)
    end
  end

  def handle
    response = yield
    raise Error, "analytical service returned #{response.code}" unless response.success?

    response.parsed_response
  rescue HTTParty::Error, SocketError, Errno::ECONNREFUSED,
         Net::OpenTimeout, Net::ReadTimeout => e
    raise Error, "analytical service unreachable: #{e.message}"
  end
end
