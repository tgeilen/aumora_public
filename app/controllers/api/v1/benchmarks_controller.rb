module Api
  module V1
    class BenchmarksController < BaseController
      before_action :authenticate_user!

      def history
        ticker = params[:ticker].presence
        return render json: { error: 'ticker is required' }, status: :bad_request unless ticker

        from = params[:from] ? Date.parse(params[:from]) : 1.year.ago.to_date
        to   = params[:to]   ? Date.parse(params[:to])   : Date.current

        client = YahooFinance::Client.new
        bars   = client.fetch_historical(ticker, from: from.to_time, to: to.to_time)
        series = bars.map { |b| { date: b[:date].to_s, price: b[:close] } }

        # Fall back to iShares NAV history when Yahoo has no data
        if series.empty?
          etf = Etf.find_by(ticker: ticker) || Etf.find_by(yahoo_ticker: ticker)
          if etf
            records = EtfPriceHistory.where(etf_id: etf.id).between(from, to)
            series  = records.map { |r| { date: r.date.to_s, price: r.nav.to_f } }
          end
        end

        render json: { ticker: ticker, series: series }, status: :ok
      end
    end
  end
end
