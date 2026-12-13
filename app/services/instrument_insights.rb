# InstrumentInsights — for 1-5 stocks: valuation against the stock's own
# history, rule-based developments (margins, cash conversion, dilution…) and
# percentile ranks within its sector. Computed by the analytical service; ETFs
# come back as not_applicable.
class InstrumentInsights
  MAX_REFS = 5
  CACHE_TTL = 30.minutes

  def initialize(refs, client: AnalyticalClient)
    @refs = Array(refs).map { |r| r.to_s.strip }.reject(&:blank?).uniq
    raise ArgumentError, "insights for 1-#{MAX_REFS} instruments (got #{@refs.size})" unless
      @refs.size.between?(1, MAX_REFS)

    @client = client
  end

  # Statuses worth caching; transient failures (rate limits, timeouts) are retried.
  FINAL_STATUSES = %w[ok not_applicable].freeze

  def call
    key = [ "instrument_insights", @refs.sort.join(","), Date.current ]
    cached = Rails.cache.read(key)
    return cached if cached

    result = compute
    Rails.cache.write(key, result, expires_in: CACHE_TTL) if self.class.complete?(result)
    result
  end

  def self.complete?(result)
    result[:instruments].any? &&
      result[:instruments].all? { |x| FINAL_STATUSES.include?(x[:status].to_s) }
  end

  private

  def compute
    resolved, unresolved = [], []
    @refs.each do |ref|
      res = InstrumentResolver.resolve(ref)
      if res.status == :resolved
        resolved << [ ref, res ]
      else
        unresolved << { ref: ref, status: res.status, candidates: InstrumentResolver.candidates_json(res) }
      end
    end

    results = resolved.any? ? fetch(resolved) : []
    instruments = resolved.each_with_index.map do |(ref, res), i|
      data = results[i] || { "status" => "error" }
      { ref: ref, type: res.type, name: res.record.name }.merge(data.symbolize_keys)
    end
    { status: instruments.any? ? "resolved" : "unknown", instruments: instruments, unresolved: unresolved }
  end

  def fetch(resolved)
    payloads = resolved.map do |_, res|
      InstrumentFundamentals.payload_for(res.type, res.record).merge(name: res.record.name)
    end
    Array(@client.insights(payloads)&.dig("results"))
  end
end
