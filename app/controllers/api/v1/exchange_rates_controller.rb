module Api
  module V1
    class ExchangeRatesController < BaseController
      DISPLAY_CURRENCIES = %w[EUR USD GBP CHF JPY SEK NOK DKK CAD AUD].freeze

      def index
        rates = DISPLAY_CURRENCIES.each_with_object({}) do |currency, hash|
          if currency == 'USD'
            hash[currency] = 1.0
          else
            rate = ExchangeRate.current_rate(currency)
            hash[currency] = rate.to_f if rate
          end
        end
        render json: rates
      end
    end
  end
end
