module Api
  module V1
    class UsersController < BaseController
      before_action :authenticate_user!, except: [:create]
      before_action :set_user, only: [:show, :update, :destroy]
      
      # GET /api/v1/users/current
      def current
        render json: current_user
      end
      
      # GET /api/v1/users/:id
      def show
        render json: @user
      end
      
      # POST /api/v1/users
      def create
        # Check if user already exists (case-insensitive)
        email = user_params[:email].downcase.strip
        Rails.logger.info "User registration attempt for email: #{email}"
        
        existing_user = User.find_by("LOWER(email) = ?", email)
        
        if existing_user
          if existing_user.confirmed?
            Rails.logger.info "Registration failed: User #{email} already exists and is confirmed"
            render json: { 
              errors: ['An account with this email address already exists. Please sign in instead.'] 
            }, status: :unprocessable_entity
          else
            # User exists but not confirmed - resend confirmation
            Rails.logger.info "Resending confirmation for existing unconfirmed user: #{email}"
            existing_user.send_confirmation_instructions
            render json: {
              message: 'An account with this email already exists but is not confirmed. We have sent a new confirmation email.',
              confirmation_required: true
            }, status: :ok
          end
        else
          # Create new user
          @user = User.new(user_params.merge(email: email))
          
          # Skip automatic confirmation email from Devise
          @user.skip_confirmation_notification!
          Rails.logger.info "Creating new user: #{email} (automatic confirmation email skipped)"
          
          if @user.save
            # Manually send confirmation email only once
            Rails.logger.info "User #{email} created successfully, sending confirmation email"
            @user.send_confirmation_instructions
            render json: {
              user: @user.as_json(only: [:id, :email, :created_at, :updated_at]),
              message: 'Registration successful! Please check your email to confirm your account.',
              confirmation_required: true
            }, status: :created
          else
            Rails.logger.warn "User creation failed for #{email}: #{@user.errors.full_messages}"
            render json: { 
              errors: @user.errors.full_messages 
            }, status: :unprocessable_entity
          end
        end
      end
      
      # PATCH /api/v1/users/active_portfolio
      def update_active_portfolio
        portfolio_id = params[:portfolio_id]

        if portfolio_id.nil?
          current_user.update!(active_portfolio: nil)
          return render json: { active_portfolio_id: nil }
        end

        portfolio = current_user.portfolios.find_by(id: portfolio_id)
        return render json: { error: 'Portfolio not found' }, status: :not_found unless portfolio

        current_user.update!(active_portfolio: portfolio)
        render json: { active_portfolio_id: portfolio.id }
      end

      # PUT/PATCH /api/v1/users/current — change your own password. Needs the
      # current one, so a stolen token alone can't lock the owner out.
      def update
        if @user.update_with_password(password_change_params)
          render json: @user.as_json(only: [:id, :email, :admin, :demo_account])
        else
          render json: { errors: @user.errors.full_messages }, status: :unprocessable_entity
        end
      end
      
      # DELETE /api/v1/users/:id
      def destroy
        @user.destroy
        head :no_content
      end
      
      private
      
      # Only ever the signed-in user: another user's id is "not found", so no
      # one can read, change or delete an account that isn't theirs.
      def set_user
        if params[:id] == 'current' || params[:id].to_s == current_user.id.to_s
          @user = current_user
        else
          render json: { error: 'Not found' }, status: :not_found
        end
      end
      
      def user_params
        params.require(:user).permit(:email, :password, :password_confirmation)
      end

      def password_change_params
        params.require(:user).permit(:current_password, :password, :password_confirmation)
      end
    end
  end
end
 