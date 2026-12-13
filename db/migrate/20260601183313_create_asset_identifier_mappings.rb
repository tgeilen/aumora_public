class CreateAssetIdentifierMappings < ActiveRecord::Migration[8.0]
  def change
    create_table :asset_identifier_mappings do |t|
      t.string :identifier,       null: false
      t.string :yahoo_ticker
      t.string :isin
      t.string :matched_name
      t.float  :similarity_score
      t.string :source,           null: false, default: "yahoo_search"
      t.timestamps
    end

    add_index :asset_identifier_mappings, :identifier, unique: true
    add_index :asset_identifier_mappings, :yahoo_ticker
    add_index :asset_identifier_mappings, :isin
  end
end
