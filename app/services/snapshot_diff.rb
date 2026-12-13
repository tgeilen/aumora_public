# SnapshotDiff — the delta between two portfolio views (ROADMAP.md M5, Phase A).
#
# Consumes two views produced by ScenarioEvaluator#view_for (base and scenario)
# and reports what changed: total value, position-level edits, sector/country
# weight shifts, concentration (effective-N, top-N), and the biggest holding
# movers. Pure arithmetic over already-computed weights — no look-through math
# here; that lives in LookThroughEngine.
class SnapshotDiff
  TOP_MOVERS = 10

  def initialize(base, scenario)
    @base = base
    @scenario = scenario
  end

  def to_h
    {
      totals:        totals,
      positions:     positions_diff,
      sectors:       weight_deltas(@base[:sectors], @scenario[:sectors]),
      countries:     weight_deltas(@base[:countries], @scenario[:countries]),
      concentration: concentration,
      top_holdings:  holding_movers,
      coverage:      { base: @base[:look_through_coverage], scenario: @scenario[:look_through_coverage] }
    }
  end

  private

  def totals
    base_value = @base[:total_value].to_f
    scen_value = @scenario[:total_value].to_f
    delta = scen_value - base_value
    {
      base_value:     base_value.round(2),
      scenario_value: scen_value.round(2),
      delta:          delta.round(2),
      delta_pct:      base_value.zero? ? nil : (delta / base_value).round(6)
    }
  end

  # Position-level edits, keyed by [kind, identifier].
  def positions_diff
    base_by = @base[:positions].index_by { |p| [ p[:kind], p[:identifier] ] }
    scen_by = @scenario[:positions].index_by { |p| [ p[:kind], p[:identifier] ] }

    added   = (scen_by.keys - base_by.keys).map { |k| present(scen_by[k]) }
    removed = (base_by.keys - scen_by.keys).map { |k| present(base_by[k]) }

    changed = (base_by.keys & scen_by.keys).filter_map do |k|
      b = base_by[k]
      s = scen_by[k]
      next if (b[:shares] - s[:shares]).abs < 1e-9

      {
        kind: s[:kind], identifier: s[:identifier], name: s[:name],
        shares: { base: b[:shares], scenario: s[:shares] },
        value:  { base: b[:value],  scenario: s[:value] },
        weight: { base: b[:weight], scenario: s[:weight], delta: (s[:weight] - b[:weight]).round(6) }
      }
    end

    { added: by_value(added), removed: by_value(removed), changed: changed.sort_by { |c| -c[:value][:scenario] } }
  end

  def concentration
    base_w = @base[:securities].map { |s| s[:weight] }
    scen_w = @scenario[:securities].map { |s| s[:weight] }
    {
      effective_n:  pair(effective_n(base_w), effective_n(scen_w)),
      top5_weight:  pair(top_weight(base_w, 5), top_weight(scen_w, 5)),
      top10_weight: pair(top_weight(base_w, 10), top_weight(scen_w, 10))
    }
  end

  # Largest look-through weight shifts across the union of both security sets.
  def holding_movers
    base_by = @base[:securities].index_by { |s| s[:identifier] }
    scen_by = @scenario[:securities].index_by { |s| s[:identifier] }

    (base_by.keys | scen_by.keys).map do |id|
      b = base_by[id]
      s = scen_by[id]
      bw = b ? b[:weight] : 0.0
      sw = s ? s[:weight] : 0.0
      {
        identifier: id, name: (s || b)[:name],
        base_weight: bw, scenario_weight: sw, delta: (sw - bw).round(6)
      }
    end.reject { |m| m[:delta].abs < 1e-6 }
       .sort_by { |m| -m[:delta].abs }
       .first(TOP_MOVERS)
  end

  # ---- helpers ----

  # Union of sector/country weights, reported as base→scenario with the delta,
  # sorted by the magnitude of the shift.
  def weight_deltas(base_list, scenario_list)
    base_by = to_weight_map(base_list)
    scen_by = to_weight_map(scenario_list)

    (base_by.keys | scen_by.keys).map do |name|
      bw = base_by[name] || 0.0
      sw = scen_by[name] || 0.0
      { name: name, base_weight: bw.round(6), scenario_weight: sw.round(6), delta: (sw - bw).round(6) }
    end.reject { |row| row[:delta].abs < 1e-6 }
       .sort_by { |row| -row[:delta].abs }
  end

  def to_weight_map(list)
    list.each_with_object({}) { |row, h| h[row[:name]] = row[:weight].to_f }
  end

  def effective_n(weights)
    sum_sq = weights.sum { |w| w * w }
    sum_sq.zero? ? 0.0 : (1.0 / sum_sq).round(2)
  end

  def top_weight(weights, n)
    weights.max(n).sum.round(6)
  end

  def pair(base, scenario)
    { base: base, scenario: scenario, delta: (scenario - base).round(6) }
  end

  def present(p)
    { kind: p[:kind], identifier: p[:identifier], name: p[:name],
      shares: p[:shares], value: p[:value], weight: p[:weight] }
  end

  def by_value(rows) = rows.sort_by { |r| -r[:value] }
end
