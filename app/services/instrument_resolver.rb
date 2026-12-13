# InstrumentResolver — turn a human ref ("Apple", "VWCE") into an Etf or Asset.
#
# Shared by the instrument-performance and ETF-holdings reads (the scenario/shock
# evaluators keep their own copies for now). Reports resolved / ambiguous / unknown
# so callers (the AI) can ask the user to clarify rather than guess.
class InstrumentResolver
  MAX_CANDIDATES = 5
  Result = Struct.new(:status, :type, :record, :candidates, keyword_init: true)

  # kind: "auto" | "etf" | "asset"
  def self.resolve(ref, kind: "auto")
    ref = ref.to_s.strip
    return Result.new(status: :invalid) if ref.blank?

    kinds = kind == "auto" ? %w[etf asset] : [ kind ]
    kinds.each do |k|
      matches = k == "etf" ? match_etfs(ref) : match_assets(ref)
      next if matches.empty?
      return Result.new(status: :resolved, type: k, record: matches.first) if matches.size == 1

      return Result.new(status: :ambiguous, type: k, candidates: matches.first(MAX_CANDIDATES))
    end

    Result.new(status: :unknown)
  end

  def self.match_etfs(ref)
    exact = Etf.where("LOWER(ticker) = ?", ref.downcase).to_a
    exact.any? ? exact : Etf.where("name ILIKE ?", "%#{ref}%").limit(MAX_CANDIDATES + 1).to_a
  end

  def self.match_assets(ref)
    exact = Asset.where("LOWER(identifier) = ?", ref.downcase).to_a
    exact.any? ? exact : Asset.where("name ILIKE ?", "%#{ref}%").limit(MAX_CANDIDATES + 1).to_a
  end

  # Candidate hashes for the AI to disambiguate against.
  def self.candidates_json(result)
    Array(result.candidates).map do |r|
      r.is_a?(Etf) ? { type: "etf", ticker: r.ticker, name: r.name } : { type: "asset", identifier: r.identifier, name: r.name }
    end
  end
end
