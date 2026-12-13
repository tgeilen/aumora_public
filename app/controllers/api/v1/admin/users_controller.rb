module Api
  module V1
    module Admin
      # The owner's user management: accounts are created here by hand, with a
      # password the admin hands over (there is no public sign-up and no email
      # delivery). Admin rights come from users.admin, granted with
      # `bin/rails users:grant_admin EMAIL=...`; anyone else gets a 404, so the
      # panel's existence isn't revealed.
      class UsersController < BaseController
        before_action :require_admin
        before_action :set_user, only: [ :destroy, :password ]

        # GET /api/v1/admin/users
        def index
          users = User.order(:created_at).left_joins(:portfolios).group(:id)
                      .select("users.*, COUNT(portfolios.id) AS portfolios_count")
          render json: users.map { |u| user_json(u).merge(portfolios_count: u.portfolios_count.to_i) }
        end

        # POST /api/v1/admin/users  { user: { email, password? } }
        # Without a password one is generated; it is returned once, here.
        def create
          password = params.dig(:user, :password).presence || generate_password
          user = User.new(email: params.dig(:user, :email).to_s.strip.downcase, password: password)
          if user.save
            render json: { user: user_json(user).merge(portfolios_count: 0), password: password }, status: :created
          else
            render json: { errors: user.errors.full_messages }, status: :unprocessable_entity
          end
        end

        # POST /api/v1/admin/users/:id/password  { password? }
        # Sets a new password (generated when none is given) and returns it once.
        def password
          return render(json: { errors: [ "Change your own password from the account menu." ] }, status: :unprocessable_entity) if @user == current_user
          return render(json: { errors: [ "The demo account's password can't be set." ] }, status: :unprocessable_entity) if @user.demo_account?

          password = params[:password].presence || generate_password
          if @user.update(password: password)
            render json: { user: user_json(@user), password: password }
          else
            render json: { errors: @user.errors.full_messages }, status: :unprocessable_entity
          end
        end

        # DELETE /api/v1/admin/users/:id — the user and everything they own.
        def destroy
          return render(json: { errors: [ "You can't delete your own account here." ] }, status: :unprocessable_entity) if @user == current_user
          return render(json: { errors: [ "The demo account can't be deleted." ] }, status: :unprocessable_entity) if @user.demo_account?

          @user.destroy!
          head :no_content
        end

        private

        def require_admin
          render json: { error: "Not found" }, status: :not_found unless current_user&.admin? && !current_user.demo_account?
        end

        def set_user
          @user = User.find_by(id: params[:id])
          render json: { error: "User not found" }, status: :not_found unless @user
        end

        def user_json(user)
          user.as_json(only: [ :id, :email, :admin, :demo_account, :created_at ])
        end

        # 4 groups of 4 unambiguous characters, e.g. "k7mq-x3fp-9twa-r2hn".
        def generate_password
          alphabet = %w[a b c d e f g h j k m n p q r s t u v w x y z 2 3 4 5 6 7 8 9]
          Array.new(4) { Array.new(4) { alphabet[SecureRandom.random_number(alphabet.size)] }.join }.join("-")
        end
      end
    end
  end
end
