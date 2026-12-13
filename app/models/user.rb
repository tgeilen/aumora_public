class User < ApplicationRecord
  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :trackable and :omniauthable
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable,
         :jwt_authenticatable, jwt_revocation_strategy: JwtDenylist
         
  has_many :portfolios, dependent: :destroy
  has_one :household_profile, dependent: :destroy
  belongs_to :active_portfolio, class_name: 'Portfolio', optional: true

  # The shared public-demo account (PublicDemo) can't be deleted through any
  # route — Devise's own DELETE /users included. Clear the flag first to remove it.
  before_destroy :keep_demo_account, prepend: true

  # The shared demo account is used by anonymous visitors: never an admin.
  validate :demo_account_is_not_admin

  # The owner's durable memory (goals, risk tolerance, …), lazily created.
  def household_memory
    household_profile&.memory || {}
  end

  private

  def keep_demo_account
    throw :abort if demo_account?
  end

  def demo_account_is_not_admin
    errors.add(:admin, "can't be set on the demo account") if demo_account? && admin?
  end
end
