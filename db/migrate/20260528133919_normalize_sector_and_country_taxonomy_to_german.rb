class NormalizeSectorAndCountryTaxonomyToGerman < ActiveRecord::Migration[8.0]
  SECTOR_MAP = {
    'Information Technology' => 'Technologie',
    'Communication Services' => 'Kommunikation',
    'Consumer Discretionary' => 'Zyklische Konsumgüter',
    'Consumer Staples'       => 'Nicht-zyklische Konsumgüter',
    'Healthcare'             => 'Gesundheitsversorgung',
    'Financials'             => 'Finanzinstitute',
    'Industrials'            => 'Industrie',
    'Materials'              => 'Materialien',
    'Energy'                 => 'Energie',
    'Real Estate'            => 'Immobilien',
    'Utilities'              => 'Versorger',
  }.freeze

  COUNTRY_MAP = {
    'United States'        => 'Vereinigte Staaten',
    'Switzerland'          => 'Schweiz',
    'Netherlands'          => 'Niederlande',
    'Sweden'               => 'Schweden',
    'Italy'                => 'Italien',
    'Spain'                => 'Spanien',
    'Denmark'              => 'Dänemark',
    'Norway'               => 'Norwegen',
    'Finland'              => 'Finnland',
    'Belgium'              => 'Belgien',
    'Austria'              => 'Österreich',
    'Australia'            => 'Australien',
    'Canada'               => 'Kanada',
    'Hong Kong'            => 'Hongkong',
    'South Korea'          => 'Korea',
    'India'                => 'Indien',
    'Brazil'               => 'Brasilien',
    'South Africa'         => 'Südafrika',
    'Singapore'            => 'Singapur',
    'Ireland'              => 'Irland',
    'Luxembourg'           => 'Luxemburg',
    'Poland'               => 'Polen',
    'Czech Republic'       => 'Tschechien',
    'Mexico'               => 'Mexiko',
    'Argentina'            => 'Argentinien',
    'Russia'               => 'Russland',
    'Saudi Arabia'         => 'Saudi-Arabien',
    'United Arab Emirates' => 'Ver. Arabische Emirate',
  }.freeze

  def up
    SECTOR_MAP.each do |english, german|
      execute "UPDATE assets SET industry = #{quote(german)} WHERE industry = #{quote(english)}"
    end

    COUNTRY_MAP.each do |english, german|
      execute "UPDATE assets SET country = #{quote(german)} WHERE country = #{quote(english)}"
    end
  end

  def down
    SECTOR_MAP.each do |english, german|
      execute "UPDATE assets SET industry = #{quote(english)} WHERE industry = #{quote(german)}"
    end

    COUNTRY_MAP.each do |english, german|
      execute "UPDATE assets SET country = #{quote(english)} WHERE country = #{quote(german)}"
    end
  end
end
