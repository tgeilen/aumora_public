# Pre-computes each portfolio's cached views (PortfolioViews) so the apps open
# on ready results instead of computing on request. Enqueued after every price
# refresh, after a held ETF's holdings sync and on a manual refresh; also on a
# 30-minute cron so caches stay warm outside market hours. Views whose cache
# key is unchanged are a cache hit, so a run costs little when nothing moved.
class PortfolioCacheWarmJob < ApplicationJob
  queue_as :default

  VIEWS = %i[performance holdings_breakdown total_holdings_exposure etf_overlap valuation risk].freeze

  def perform(portfolio_ids = nil)
    scope = portfolio_ids ? Portfolio.where(id: portfolio_ids) : Portfolio.all
    scope.includes(portfolio_entries: :etf, portfolio_asset_entries: :asset).find_each do |portfolio|
      next if portfolio.portfolio_entries.empty? && portfolio.portfolio_asset_entries.empty?

      warm(portfolio)
    end
  end

  private

  def warm(portfolio)
    views = PortfolioViews.new(portfolio)
    VIEWS.each do |view|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      views.public_send(view)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      Rails.logger.info("[PortfolioCacheWarmJob] portfolio #{portfolio.id} #{view} #{(elapsed * 1000).round}ms") if elapsed > 0.5
    rescue StandardError => e
      # One failing view (e.g. analytical service down) must not block the rest.
      Rails.logger.warn("[PortfolioCacheWarmJob] portfolio #{portfolio.id} #{view} failed: #{e.class}: #{e.message}")
    end
  end
end
