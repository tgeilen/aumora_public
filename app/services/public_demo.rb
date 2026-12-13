# PublicDemo — the no-login demo. Every visitor is signed in as one shared,
# read-only account (`users.demo_account`) that owns one sample portfolio
# (DemoPortfolio). Writes are refused in Api::V1::BaseController, and the chat
# replays recorded answers (DemoChatAnswer) instead of calling the AI.
module PublicDemo
  EMAIL = "demo@aumora.invalid".freeze

  # Example prompts the demo answers, grouped as in the chat's landing state.
  PROMPTS = [
    [ "Understand", [ "What is my biggest exposure?", "How concentrated am I?", "What is my geographic breakdown?" ] ],
    [ "Simulate", [ "What if I sell Apple and buy a world ETF?", "How would a 15% tech drop hit me?" ] ],
    [ "Plan", [ "Could I reach €1M by 2045 saving €1,000/mo?", "What could this be worth in 15 years?" ] ],
    [ "Explore", [ "How has my biggest holding performed?", "What's inside my largest ETF?" ] ]
  ].freeze

  # Recorded answers are in this currency, whatever the visitor displays.
  CURRENCY = "EUR".freeze

  module_function

  # The shared demo account, created on first use. It has a random password
  # nobody knows, so it can only be entered through POST /demo_session. Looked
  # up by the flag, never by email, so a registration can't pose as it.
  def user
    User.find_by(demo_account: true) || create_user
  end

  # The demo account's sample portfolio, built once (locked, so two first
  # visitors at once don't build two).
  def portfolio(demo_user = user)
    demo_user.with_lock { DemoPortfolio.new(demo_user).call }
  end

  # On a fresh deploy nothing is recorded yet: the first demo session queues
  # the recording (at most once per 15 minutes, so visitors can't pile up runs).
  def ensure_recorded
    return if DemoChatAnswer.exists?
    return unless Rails.cache.write("public_demo:recording", true, unless_exist: true, expires_in: 15.minutes)

    DemoChatRecordJob.perform_later
  end

  # A JWT for the demo account (expires like any login token).
  def token(demo_user = user)
    Warden::JWTAuth::UserEncoder.new.call(demo_user, :user, nil).first
  end

  # [[group label, [prompt, …]], …] in display order, with positions.
  def prompt_list
    PROMPTS.flat_map { |group, prompts| prompts.map { |p| [ group, p ] } }
  end

  def create_user
    password = SecureRandom.base58(32)
    User.create!(email: EMAIL, password: password, password_confirmation: password, demo_account: true)
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
    User.find_by!(demo_account: true)
  end
  private_class_method :create_user
end
