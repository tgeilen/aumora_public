require "test_helper"

class MixStatisticsTest < ActiveSupport::TestCase
  class FakeHistory
    def initialize(series) = @series = series
    def closes(tickers, from:, to: Date.current) = tickers.to_h { |t| [ t, @series.fetch(t, {}) ] }
  end

  # n business days of closes growing by `daily` each day.
  def series(n, daily, start: Date.new(2020, 1, 1))
    d = start
    (0...n).each_with_object({}) do |i, h|
      d += 1 while d.saturday? || d.sunday?
      h[d] = 100.0 * (1 + daily)**i
      d += 1
    end
  end

  def holding(t, w) = MixStatistics::Holding.new(name: t, ticker: t, weight: w)

  test "weighted daily-rebalanced return over the common window" do
    hist = FakeHistory.new("A" => series(600, 0.0004), "B" => series(600, 0.0008))
    stats = MixStatistics.new([ holding("A", 0.5), holding("B", 0.5) ], history: hist).call

    # 0.06% per business day, daily rebalanced 50/50 -> ~16.3% a year
    assert stats[:annualized_return].between?(0.15, 0.17), stats.inspect
    assert_in_delta 0.0, stats[:volatility], 1e-6 # constant growth: no variance
    assert_equal 1.0, stats[:coverage]
  end

  test "instruments without enough history are excluded and reported" do
    hist = FakeHistory.new("A" => series(600, 0.0004), "SHORT" => series(30, 0.01))
    stats = MixStatistics.new([ holding("A", 0.75), holding("SHORT", 0.25) ], history: hist).call
    assert_equal 0.75, stats[:coverage]
    assert_equal [ "SHORT" ], stats[:excluded]
  end

  test "a small young listing does not shorten the window" do
    hist = FakeHistory.new("OLD" => series(2000, 0.0004), "YOUNG" => series(300, 0.002, start: Date.new(2026, 1, 1)))
    stats = MixStatistics.new([ holding("OLD", 0.95), holding("YOUNG", 0.05) ], history: hist).call
    assert_operator stats[:years], :>, 7
    assert_equal [ "YOUNG" ], stats[:excluded]
    assert_equal 0.95, stats[:coverage]
  end

  test "no usable history returns nil" do
    assert_nil MixStatistics.new([ holding("X", 1.0) ], history: FakeHistory.new({})).call
  end
end
