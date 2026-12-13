Rails.application.routes.draw do
  devise_for :users
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # API Routes
  namespace :api do
    namespace :v1 do
      match '*path', to: 'base#options', via: :options
      resources :users, only: [:show, :create, :update, :destroy]
      get 'users/current', to: 'users#current'
      patch 'users/active_portfolio', to: 'users#update_active_portfolio'
      
      # Email confirmation routes
      get 'confirmations', to: 'confirmations#show'
      post 'confirmations', to: 'confirmations#create'
      
      # Password reset routes
      post 'passwords', to: 'passwords#create'    # Request password reset
      put 'passwords', to: 'passwords#update'     # Reset password with token
      patch 'passwords', to: 'passwords#update'   # Alternative method for reset
      
      # The owner's user management (users.admin only)
      namespace :admin do
        resources :users, only: [:index, :create, :destroy] do
          member { post 'password' }
        end
      end

      # Public demo (no login): a session for the shared read-only demo account
      post 'demo_session', to: 'demo#create'
      get 'demo/prompts', to: 'demo#prompts'

      # User portfolios routes
      get 'users/current/portfolios', to: 'portfolios#index'
      
      # Portfolio routes with nested entries
      post 'portfolios/demo', to: 'portfolios#demo'
      resources :portfolios do
        member do
          get 'holdings_breakdown'
          get 'etf_holdings_breakdown'
          get 'asset_holdings_breakdown'
          get 'total_holdings_exposure'
          get 'snapshot'
          get 'valuation'
          get 'risk'
          post 'risk/recompute', to: 'portfolios#recompute_risk', as: 'recompute_risk'
          get 'performance'
          post 'refresh'
          get 'etf_overlap'
          post 'chat'
          post 'chat/stream', to: 'chat_stream#create', as: 'chat_stream'
          post 'scenario'
          post 'shock'
          get 'instrument_performance'
          get 'instrument_fundamentals'
          get 'instrument_financials'
          get 'instrument_comparison'
          get 'instrument_insights'
          get 'instrument_analysis'
          get 'etf_top_holdings'
          get 'projection'
          post 'projection'
          get 'contribution'
          get 'correlation'
          get 'holdings_performance'
          get 'category_members'
          get 'look_through_flow'
          get 'household_memory', to: 'portfolios#show_household_memory'
          post 'household_memory'
        end
        resources :entries, controller: 'portfolio_entries', only: [:create, :update, :destroy]
        resources :asset_entries, controller: 'portfolio_asset_entries'
        resources :change_proposals, controller: 'portfolio_change_proposals', only: [:create, :show] do
          member do
            post 'apply'
            post 'reject'
          end
        end
        resources :conversations, only: [:index, :create, :show, :update, :destroy] do
          member do
            post 'messages', to: 'conversations#create_messages'
          end
        end
      end
      
      # ETF routes
      resources :etfs, only: [:index, :show] do
        member do
          get 'holdings'
        end
      end
      
      # Asset routes
      resources :assets, only: [:index, :show]
      get 'overlapping_assets', to: 'assets#overlapping'
      get 'resolve_isin', to: 'isin_lookup#show'
      get 'exchange_rates', to: 'exchange_rates#index'
      
      # Authentication routes
      devise_scope :user do
        post 'login', to: 'sessions#create'
        delete 'logout', to: 'sessions#destroy'
      end

      match 'etfs/sync', to: 'etf_sync#sync', via: [:get, :post]
      get 'benchmarks/history', to: 'benchmarks#history'
    end
  end

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Defines the root path route ("/")
  root "home#index"

  # Sidekiq web UI (protected in production)
  require 'sidekiq/web'
  require 'sidekiq/cron/web'
  
  # Protect Sidekiq web UI in production
  if Rails.env.production?
    Sidekiq::Web.use Rack::Auth::Basic do |username, password|
      # Credentials from the environment only: with none set, nobody gets in
      # (there is no default password to guess).
      expected_user = ENV['SIDEKIQ_USERNAME'].to_s
      expected_password = ENV['SIDEKIQ_PASSWORD'].to_s
      expected_user.present? && expected_password.present? &&
        ActiveSupport::SecurityUtils.secure_compare(username.to_s, expected_user) &&
        ActiveSupport::SecurityUtils.secure_compare(password.to_s, expected_password)
    end
  end
  
  mount Sidekiq::Web => '/sidekiq'

  # Serve frontend application
  get '*path', to: 'application#frontend', constraints: ->(request) { !request.xhr? && request.format.html? }
end
