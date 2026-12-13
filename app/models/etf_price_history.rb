class EtfPriceHistory < ApplicationRecord
  belongs_to :etf

  scope :between, ->(from, to) { where(date: from..to).order(:date) }
end
