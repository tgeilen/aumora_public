class UserSerializer
  include JSONAPI::Serializer
  attributes :id, :email, :created_at, :active_portfolio_id
end
