module Api
  module V1
    class PortfoliosController < BaseController
      include AiChat
      before_action :authenticate_user!
      before_action :limit_list_sizes, only: [ :scenario, :shock, :projection ]
      before_action :set_portfolio, only: [ :show, :update, :destroy, :refresh, :holdings_breakdown, :etf_holdings_breakdown, :asset_holdings_breakdown, :total_holdings_exposure, :snapshot, :valuation, :risk, :recompute_risk, :performance, :etf_overlap, :chat, :scenario, :shock, :instrument_performance, :instrument_fundamentals, :instrument_financials, :instrument_comparison, :instrument_insights, :instrument_analysis, :etf_top_holdings, :household_memory, :show_household_memory, :projection, :contribution, :correlation, :holdings_performance, :category_members, :look_through_flow ]

      def index
        portfolios = current_user.portfolios
                       .includes(portfolio_entries: :etf)
                       .includes(portfolio_asset_entries: :asset)

        render json: portfolios.map { |portfolio|
          portfolio.as_json(
            include: {
              portfolio_entries: {
                include: :etf,
                methods: [ :current_price, :current_value ]
              },
              portfolio_asset_entries: {
                include: :asset,
                methods: [ :current_price, :current_value ]
              }
            }
          ).merge(
            "total_value" => portfolio.total_allocation,
            "last_etf_sync_at" => portfolio.last_etf_sync_at
          )
        }, status: :ok
      end

      def show
        render json: @portfolio.as_json(
          include: {
            portfolio_entries: {
              include: :etf,
              methods: [ :current_price, :current_value ]
            },
            portfolio_asset_entries: {
              include: :asset,
              methods: [ :current_price, :current_value ]
            }
          }
        ).merge(
          "total_value" => @portfolio.total_allocation,
          "last_etf_sync_at" => @portfolio.last_etf_sync_at
        ), status: :ok
      end

      # The user's demo portfolio (created on first use) — the app's demo mode.
      def demo
        portfolio = DemoPortfolio.new(current_user).call
        render json: portfolio.as_json.merge("total_value" => portfolio.total_allocation), status: :ok
      end

      def create
        portfolio = current_user.portfolios.build(portfolio_params)
        if portfolio.save
          render json: portfolio.as_json(
            include: {
              portfolio_entries: {
                include: :etf,
                methods: [ :current_price, :current_value ]
              },
              portfolio_asset_entries: {
                include: :asset,
                methods: [ :current_price, :current_value ]
              }
            }
          ).merge(
            "total_value" => portfolio.total_allocation,
            "last_etf_sync_at" => portfolio.last_etf_sync_at
          ), status: :created
        else
          render json: { errors: portfolio.errors.full_messages }, status: :unprocessable_entity
        end
      end

      def update
        if @portfolio.update(portfolio_params)
          render json: @portfolio.as_json(
            include: {
              portfolio_entries: {
                include: :etf,
                methods: [ :current_price, :current_value ]
              },
              portfolio_asset_entries: {
                include: :asset,
                methods: [ :current_price, :current_value ]
              }
            }
          ).merge(
            "total_value" => @portfolio.total_allocation,
            "last_etf_sync_at" => @portfolio.last_etf_sync_at
          ), status: :ok
        else
          render json: { errors: portfolio.errors.full_messages }, status: :unprocessable_entity
        end
      end

      def destroy
        @portfolio.destroy
        head :no_content
      end

      def holdings_breakdown
        render json: portfolio_views.holdings_breakdown, status: :ok
      end

      def etf_holdings_breakdown
        render json: portfolio_views.etf_holdings_breakdown, status: :ok
      end

      def asset_holdings_breakdown
        render json: portfolio_views.asset_holdings_breakdown, status: :ok
      end

      def total_holdings_exposure
        render json: portfolio_views.total_holdings_exposure, status: :ok
      end

      # "Refresh from source": live quotes for the held positions, then every
      # cached view of this portfolio (look-through, valuation, performance,
      # risk, the held tickers' price histories) is recomputed on its next read.
      # The app calls this on pull-to-refresh and then refetches its queries.
      def refresh
        PriceRefreshJob.perform_now(@portfolio.id)
        PortfolioCache.bust!(@portfolio.id)
        PortfolioRiskAssembler.bust_series!(@portfolio)
        PortfolioViews.new(load_portfolio, force: true).performance
        PortfolioCacheWarmJob.perform_later([ @portfolio.id ])
        render json: { status: "ok", refreshed_at: Time.current.utc.iso8601 }, status: :ok
      end

      # Canonical structured snapshot consumed by the analytical/AI services.
      # See app/services/portfolio_snapshot.rb (ROADMAP.md M1).
      def snapshot
        render json: PortfolioSnapshot.new(@portfolio).to_h, status: :ok
      end

      # Look-through blended valuation, computed by the analytical service
      # from the portfolio snapshot's securities (ROADMAP.md M2).
      # Cached per composition + ETF holdings, see PortfolioValuation.
      def valuation
        render json: portfolio_views.valuation, status: :ok
      rescue AnalyticalClient::Error => e
        render json: { error: "Analytical service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # Returns-based risk metrics over the current-weights portfolio. Rails
      # assembles the price series (Yahoo + iShares NAV); the analytical service
      # computes volatility, beta, Sharpe, drawdown, VaR/ES per window (M4).
      #
      # The full result (incl. the Monte-Carlo cloud) is cached per portfolio
      # *composition*: the cache key folds in the holdings fingerprint, so adding
      # or removing a position recomputes on the next load, while price drift
      # reuses the cache. The 12h TTL refreshes prices for an unchanged book.
      def risk
        render json: portfolio_views.risk, status: :ok
      rescue AnalyticalClient::Error => e
        render json: { error: "Analytical service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # Manual force-refresh: busts the cached risk result *and* the per-ticker
      # price series, re-fetches from Yahoo, and recomputes from scratch. Used by
      # the "Recompute" button (e.g. after a rebalance that didn't change which
      # positions are held, so the composition fingerprint is unchanged).
      def recompute_risk
        render json: PortfolioViews.new(@portfolio, force: true).risk, status: :ok
      rescue AnalyticalClient::Error => e
        render json: { error: "Analytical service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # Conversational Q&A over the portfolio. Core assembles a condensed snapshot
      # (computed facts) and forwards it with the question + prior turns to the AI
      # service, which narrates via Claude. The engine computes / the AI narrates —
      # this action holds no portfolio math (ROADMAP.md M3, VISION.md §6.1).
      def chat
        return render json: { error: "Question is required" }, status: :bad_request if chat_question.blank?

        answer = with_ai_service_auth { |auth| AiClient.chat(chat_payload(@portfolio), auth: auth) }
        render json: answer, status: :ok
      rescue AiClient::Error => e
        render json: { error: "AI service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # What-if position scenario: apply structured buy/sell/resize/replace
      # mutations to a virtual copy of the portfolio and return base, scenario,
      # and the diff. No DB writes — the engine computes a hypothetical position
      # set, the AI narrates the diff (ROADMAP.md M5, VISION.md §6.1).
      def scenario
        mutations = params.permit(mutations: [
          :action, :kind, :ref, :shares, :value, :fraction, :all,
          :to_shares, :to_value, :to_weight, :from_ref, :to_ref
        ]).fetch(:mutations, [])

        return render json: { error: "mutations array is required" }, status: :bad_request unless mutations.is_a?(Array)

        currency, rate = display_currency_and_rate
        render json: ScenarioEvaluator.new(@portfolio, mutations.map(&:to_h), currency: currency, rate: rate).call,
               status: :ok
      end

      # Instantaneous market-shock scenario: apply % moves to securities/sectors/
      # ETFs and revalue the look-through. No DB writes; same diff shape as #scenario
      # (ROADMAP.md M5 Phase B, VISION.md §6.1).
      def shock
        shocks = params.permit(shocks: [ :target, :ref, :pct ]).fetch(:shocks, [])
        return render json: { error: "shocks array is required" }, status: :bad_request unless shocks.is_a?(Array)

        # Optional position changes applied before the shock (shock an adjusted book).
        changes = params.permit(changes: [
          :action, :kind, :ref, :shares, :value, :fraction, :all,
          :to_shares, :to_value, :to_weight, :from_ref, :to_ref
        ]).fetch(:changes, [])

        currency, rate = display_currency_and_rate
        render json: MarketShockEvaluator.new(@portfolio, shocks.map(&:to_h),
                                              changes: changes.map(&:to_h), currency: currency, rate: rate).call,
               status: :ok
      end

      # Price history + return for a single stock or ETF (for the chat's
      # performance chart). Resolves a human ref to its Yahoo ticker.
      def instrument_performance
        from = params[:from] ? Date.parse(params[:from]) : 1.year.ago.to_date
        render json: instrument_cached(:performance, ttl: 1.hour) {
          InstrumentPerformance.new(params[:ref], kind: params[:kind].presence || "auto", from: from).call
        }, status: :ok
      end

      # One stock or ETF's current fundamentals (P/E, P/B, yield, margins, EPS,
      # 52-week range) for the chat agent. Live from Yahoo via the analytical service.
      def instrument_fundamentals
        render json: instrument_cached(:fundamentals, ttl: 1.hour) {
          InstrumentFundamentals.new(params[:ref], kind: params[:kind].presence || "auto").call
        }, status: :ok
      rescue AnalyticalClient::Error => e
        render json: { error: "Analytical service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # One company's income statement, balance sheet and cash flow over time, with
      # margins/growth/CAGRs (SEC EDGAR annual when available, else Yahoo).
      def instrument_financials
        render json: instrument_cached(:financials, ttl: 12.hours) {
          InstrumentFinancials.new(
            params[:ref], kind: params[:kind].presence || "auto",
            frequency: params[:frequency].presence || "annual",
            periods: params[:periods].presence || 5,
            source: params[:source].presence || "auto"
          ).call
        }, status: :ok
      rescue AnalyticalClient::Error => e
        render json: { error: "Analytical service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # 2-5 stocks/ETFs side by side: fundamentals + performance over one window,
      # plus a rebased chart series. refs: comma-separated or repeated refs[].
      def instrument_comparison
        from = params[:from] ? Date.parse(params[:from]) : 1.year.ago.to_date
        render json: instrument_cached(:comparison, ttl: 1.hour) {
          InstrumentComparison.new(split_refs, from: from).call
        }, status: :ok
      rescue ArgumentError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # Valuation vs. own history, developments and sector percentiles for
      # 1-5 stocks (refs comma-separated).
      def instrument_insights
        render json: instrument_cached(:insights, ttl: 6.hours) { InstrumentInsights.new(split_refs).call },
               status: :ok
      rescue ArgumentError => e
        render json: { error: e.message }, status: :unprocessable_entity
      rescue AnalyticalClient::Error => e
        render json: { error: "Analytical service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # AI-written analysis of the compared stocks, narrated from the computed
      # comparison + insights (cached per refs/window/day).
      def instrument_analysis
        from = params[:from] ? Date.parse(params[:from]) : 1.year.ago.to_date
        render json: InstrumentAnalysis.new(split_refs, from: from).call(cached_only: demo_account?), status: :ok
      rescue ArgumentError => e
        render json: { error: e.message }, status: :unprocessable_entity
      rescue AnalyticalClient::Error, AiClient::Error => e
        render json: { error: "Analysis unavailable", detail: e.message }, status: :service_unavailable
      end

      # An ETF's largest constituents (for the chat's holdings chart).
      def etf_top_holdings
        render json: instrument_cached(:etf_top_holdings, ttl: 1.day) {
          EtfTopHoldings.new(params[:ref], limit: params[:limit].presence || 20).call
        }, status: :ok
      end

      # Monte Carlo wealth projection (ROADMAP.md M5 Phase C). Current value +
      # an expected-return assumption (conservative 7% default, overridable) +
      # the portfolio's volatility + horizon + optional monthly contribution +
      # goal -> probabilistic paths. The analytical service simulates.
      # Monte-Carlo wealth projection. By default it projects the saved portfolio;
      # hypotheticals are first-class (so the AI never has to compute anything):
      #   lump_sum     one-off amount invested at the start (display currency)
      #   start_value  override the starting value (0 = a savings plan on its own)
      #   changes      buy/sell/resize/replace on the saved book (as #scenario)
      #   mix          [{ref, weight}] a standalone allocation instead of the book
      #   expected_return  a decimal, or "historical" = the allocation's own
      #                annualized return over up to 10 years (MixStatistics)
      # Volatility comes from the risk engine for the saved book, and from the
      # allocation's own price history for a hypothetical one.
      def projection
        currency, rate = display_currency_and_rate
        allocation = projection_allocation
        return render(json: allocation[:clarify], status: :ok) if allocation[:clarify]

        hypothetical = allocation[:hypothetical]
        historical = params[:expected_return].to_s == "historical"
        mix = (hypothetical || historical) ? allocation[:stats].call : nil

        vol, vol_source =
          if hypothetical && mix then [ mix[:volatility], "allocation's own price history #{mix[:from]}–#{mix[:to]}" ]
          else portfolio_volatility
          end
        expected_return, return_source =
          if historical && mix then [ mix[:annualized_return], "historical #{mix[:from]}–#{mix[:to]} (#{mix[:years]}y)" ]
          elsif params[:expected_return].present? && !historical then [ params[:expected_return].to_f, "custom" ]
          else [ 0.07, historical ? "default_conservative (no usable price history)" : "default_conservative" ]
          end

        base_value = params[:start_value].present? ? params[:start_value].to_f : (allocation[:value_usd] * rate).round(2)
        lump_sum = params[:lump_sum].to_f
        payload = {
          value:                (base_value + lump_sum).round(2),
          expected_return:      expected_return,
          volatility:           vol,
          years:                projection_years,
          monthly_contribution: params[:monthly_contribution].to_f,
          goal:                 params[:goal].present? ? params[:goal].to_f : nil
        }
        result = AnalyticalClient.projection(payload).merge(
          "currency" => currency,
          "assumption" => {
            "expected_return" => expected_return,
            "expected_return_source" => return_source,
            "volatility" => vol,
            "volatility_source" => vol_source,
            "portfolio" => allocation[:label],
            "base_value" => base_value,
            "lump_sum" => lump_sum,
            "history_coverage" => mix&.dig(:coverage),
            "history_excluded" => mix&.dig(:excluded).presence
          }.compact
        )
        render json: result, status: :ok
      rescue AnalyticalClient::Error => e
        render json: { error: "Analytical service unavailable", detail: e.message },
               status: :service_unavailable
      end

      # What drove the return over a window, per holding (price / dividends /
      # currency), vs. the MSCI ACWI. ?from=YYYY-MM-DD (default: start of year).
      def contribution
        from = params[:from].present? ? Date.parse(params[:from]) : Date.current.beginning_of_year
        currency = params[:currency].presence&.upcase || "EUR"
        result = PortfolioCache.new(@portfolio).fetch(:contribution, depends_on: %i[composition], params: [ from, Date.current, currency ],
                                                                     ttl: ReturnContribution::CACHE_TTL, force: refresh_requested?) do
          ReturnContribution.new(@portfolio, from: from, currency: currency).call
        end
        render json: result, status: :ok
      rescue Date::Error
        render json: { error: "invalid from date" }, status: :unprocessable_entity
      end

      # Positions flowing into their biggest look-through companies (Exposure tab).
      def look_through_flow
        top = params[:top].to_i.clamp(3, 8)
        top = 5 if params[:top].blank?
        render json: portfolio_views.look_through_flow(top: top), status: :ok
      end

      # Top look-through holdings per sector/country (Holdings > Sectors/Countries).
      def category_members
        render json: portfolio_views.category_members, status: :ok
      end

      # Each holding's % performance next to the portfolio's (Overview "Holdings").
      def holdings_performance
        from = params[:from].present? ? Date.parse(params[:from]) : PortfolioViews.default_performance_from
        result = PortfolioCache.new(@portfolio).fetch(:holdings_performance, depends_on: %i[composition prices],
                                                                             params: [ from ], force: refresh_requested?) do
          HoldingsPerformance.new(@portfolio, from: from, force: refresh_requested?).call
        end
        render json: result, status: :ok
      rescue Date::Error
        render json: { error: "invalid from date" }, status: :unprocessable_entity
      end

      # Correlation matrix + near-duplicate pairs. ?refs=a,b,c (default: held).
      def correlation
        refs = params[:refs].to_s.split(",").map(&:strip).reject(&:blank?)
        result =
          if refs.empty?
            PortfolioCache.new(@portfolio).fetch(:correlation, depends_on: %i[composition], ttl: 12.hours, force: refresh_requested?) do
              InstrumentCorrelation.new(@portfolio).call
            end
          else
            Rails.cache.fetch([ "instrument_correlation", refs.map(&:downcase).sort.join(","), Date.current ],
                              expires_in: 12.hours, force: refresh_requested?) do
              InstrumentCorrelation.new(@portfolio, refs: refs).call
            end
          end
        render json: result, status: :ok
      end

      # The owner's stored household memory (for the Memory panel).
      def show_household_memory
        render json: { memory: current_user.household_memory }, status: :ok
      end

      # AI-managed household memory: merge durable facts (goals, risk tolerance,
      # constraints) into the owner's profile so Aumora remembers them next session.
      # Also used by the Memory panel (a blank value forgets a fact).
      def household_memory
        facts = params.require(:facts)
        facts = facts.to_unsafe_h if facts.respond_to?(:to_unsafe_h)
        profile = current_user.household_profile || current_user.build_household_profile
        profile.merge_facts(facts)
        profile.save!
        render json: { status: "ok", memory: profile.memory }, status: :ok
      end

      def performance
        from = params[:from] ? Date.parse(params[:from]) : 1.year.ago.to_date
        to   = params[:to]   ? Date.parse(params[:to])   : Date.current
        render json: portfolio_views.performance(from: from, to: to), status: :ok
      end

      def etf_overlap
        render json: portfolio_views.etf_overlap, status: :ok
      end

      private

      # refs: comma-separated and/or repeated refs[] params.
      def split_refs
        Array(params[:refs]).flat_map { |r| r.to_s.split(",") }.map(&:strip).reject(&:blank?)
      end

      # Years to the projection horizon, from `years` or `target_year` (else 10).
      # What a projection runs on: the saved book, the book after `changes`, or a
      # standalone `mix`. Unresolved instruments come back as :clarify.
      def projection_allocation
        if params[:mix].present?
          rows = Array(params[:mix]).map { |m| m.respond_to?(:to_unsafe_h) ? m.to_unsafe_h : m.to_h }
          resolved = rows.map { |m| [ m, InstrumentResolver.resolve(m["ref"]) ] }
          bad = resolved.reject { |_, r| r.status == :resolved }
          if bad.any?
            return { clarify: { status: "needs_clarification",
                                unresolved: bad.map { |m, r| { ref: m["ref"], status: r.status, candidates: InstrumentResolver.candidates_json(r) } } } }
          end

          holdings = resolved.map do |m, r|
            ticker = r.type == "etf" ? r.record.yahoo_ticker.presence : (r.record.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(r.record.identifier))
            MixStatistics::Holding.new(name: r.record.name, ticker: ticker, weight: m["weight"].to_f)
          end
          label = holdings.map { |h| "#{h.name} #{(h.weight * 100).round}%" }.join(", ")
          return { hypothetical: true, value_usd: @portfolio.total_allocation.to_f, label: "mix: #{label}",
                   stats: -> { MixStatistics.new(holdings).call } }
        end

        etf = @portfolio.portfolio_entries.map { |e| ScenarioEvaluator::EtfPosition.new(etf: e.etf, shares: e.shares, price: e.current_price) }
        asset = @portfolio.portfolio_asset_entries.map { |e| ScenarioEvaluator::AssetPosition.new(asset: e.asset, shares: e.shares, price: e.current_price) }
        changes = Array(params[:changes]).map { |c| c.respond_to?(:to_unsafe_h) ? c.to_unsafe_h : c.to_h }
        if changes.any?
          mutator = PositionMutator.new(etf, asset).apply_all(changes)
          bad = mutator.resolution.reject { |r| r[:status].to_s == "resolved" }
          return { clarify: { status: "needs_clarification", unresolved: bad } } if bad.any?

          etf, asset = mutator.etf_positions, mutator.asset_positions
        end
        value_usd = etf.sum(&:current_value) + asset.sum(&:current_value)
        { hypothetical: changes.any?, value_usd: value_usd.to_f,
          label: changes.any? ? "saved portfolio with changes" : "saved portfolio",
          stats: -> { MixStatistics.from_positions(etf, asset).call } }
      end

      MAX_PROJECTION_YEARS = 60.0
      MAX_LIST_ITEMS = 25

      # Each change/shock/mix entry may resolve a ticker (and fetch its prices),
      # so the lists a request may carry are bounded.
      def limit_list_sizes
        too_long = %i[mutations shocks changes mix].find { |k| params[k].respond_to?(:size) && params[k].size > MAX_LIST_ITEMS }
        return unless too_long

        render json: { error: "Too many #{too_long} (at most #{MAX_LIST_ITEMS})" }, status: :unprocessable_entity
      end

      def projection_years
        years =
          if params[:years].present? then params[:years].to_f
          elsif params[:target_year].present? then (params[:target_year].to_i - Date.current.year).to_f
          else 10.0
          end
        years.clamp(0.0, MAX_PROJECTION_YEARS)
      end

      # The portfolio's annualized volatility from its longest risk window.
      # Returns [vol, source]; falls back to a market-typical 0.16 if risk is
      # unavailable, labelled honestly so the projection states what it used.
      def portfolio_volatility
        windows = portfolio_views.risk["windows"] || []
        vol = windows.select { |w| w["volatility"] }
                     .max_by { |w| w["window_years"].to_i }
                     &.fetch("volatility")&.to_f
        vol ? [ vol, "portfolio (returns-based)" ] : [ 0.16, "market estimate" ]
      rescue StandardError
        [ 0.16, "market estimate" ]
      end

      # Positions with their ETF/asset only. (Eager-loading every ETF's holdings
      # here pulled ~60k rows across all sync dates on each request; the
      # look-through loads just the latest holdings itself.)
      def set_portfolio
        @portfolio = load_portfolio
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Portfolio not found" }, status: :not_found
      end

      def load_portfolio
        current_user.portfolios
                    .includes(portfolio_entries: :etf, portfolio_asset_entries: :asset)
                    .find(params[:id])
      end

      def portfolio_views
        @portfolio_views ||= PortfolioViews.new(@portfolio, force: refresh_requested?)
      end

      # Never for the public demo: a forced recompute is expensive.
      def refresh_requested?
        !demo_account? && ActiveModel::Type::Boolean.new.cast(params[:refresh])
      end

      # Portfolio-independent instrument reads (Yahoo/SEC via the analytical
      # service), cached globally by their query; ?refresh=1 goes to the source.
      # Only resolved results are cached, never "no data"/rate-limited replies.
      def instrument_cached(name, ttl:)
        query = request.query_parameters.except("refresh").sort.to_h
        key = "instr:#{name}:#{Digest::SHA1.hexdigest(query.to_json)}"
        unless refresh_requested?
          hit = Rails.cache.read(key)
          return hit if hit
        end

        result = yield
        Rails.cache.write(key, result, expires_in: ttl) if result.is_a?(Hash) && result[:status].to_s == "resolved"
        result
      end

      def portfolio_params
        params.require(:portfolio).permit(:name)
      end
    end
  end
end
