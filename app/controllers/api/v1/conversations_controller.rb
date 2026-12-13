module Api
  module V1
    # CRUD for persisted chat conversations, nested under a portfolio and scoped to
    # the current user. Messages are appended per turn by the frontend after a
    # streamed answer completes (ROADMAP M3).
    class ConversationsController < BaseController
      before_action :authenticate_user!
      before_action :set_portfolio
      before_action :set_conversation, only: [ :show, :update, :destroy, :create_messages ]

      def index
        render json: @portfolio.conversations.order(updated_at: :desc).map { |c| summary(c) }, status: :ok
      end

      def create
        conversation = @portfolio.conversations.create!(title: title_param.presence || "New conversation")
        render json: summary(conversation), status: :created
      end

      def show
        render json: summary(@conversation).merge(
          messages: @conversation.chat_messages.map { |m| message_json(m) }
        ), status: :ok
      end

      def update
        @conversation.update!(title: title_param.presence || @conversation.title)
        render json: summary(@conversation), status: :ok
      end

      def destroy
        @conversation.destroy!
        head :no_content
      end

      # Append a turn (the user message + the assistant message with its events).
      def create_messages
        ActiveRecord::Base.transaction do
          Array(params[:messages]).each do |raw|
            m = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
            role = m["role"].to_s
            next unless %w[user assistant].include?(role)

            @conversation.chat_messages.create!(role: role, content: m["content"].to_s, events: m["events"] || [])
          end
          @conversation.touch # bump updated_at so it sorts to the top
        end
        render json: summary(@conversation), status: :ok
      end

      private

      def set_portfolio
        @portfolio = current_user.portfolios.find(params[:portfolio_id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Portfolio not found" }, status: :not_found
      end

      def set_conversation
        @conversation = @portfolio.conversations.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Conversation not found" }, status: :not_found
      end

      def title_param
        params[:title].to_s.strip
      end

      def summary(conversation)
        {
          id: conversation.id, title: conversation.title, message_count: conversation.message_count,
          created_at: conversation.created_at.iso8601, updated_at: conversation.updated_at.iso8601
        }
      end

      def message_json(message)
        { id: message.id, role: message.role, content: message.content, events: message.events }
      end
    end
  end
end
