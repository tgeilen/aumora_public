class AddDemoAccountToUsers < ActiveRecord::Migration[8.0]
  def change
    # The shared, read-only account behind the public (no-login) demo.
    add_column :users, :demo_account, :boolean, null: false, default: false
  end
end
