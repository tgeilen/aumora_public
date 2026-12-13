# Thin client for the Python AI intelligence service (ROADMAP.md M3).
#
# Core posts a condensed Portfolio Snapshot + the user's question + prior turns;
# the AI service narrates it via Claude and returns the answer. Reached by service
# name on the Coolify network in production; localhost in development. Mirrors
# AnalyticalClient's shape so both Python services are wired the same way.
require "net/http"

class AiClient
  include HTTParty

  base_uri ENV.fetch("AI_SERVICE_URL", "http://localhost:8001")
  default_timeout 30

  class Error < StandardError; end

  def self.chat(payload, auth: nil) = new.chat(payload, auth: auth)
  def self.chat_stream(payload, auth: nil, &block) = new.chat_stream(payload, auth: auth, &block)
  def self.analyze(payload) = new.analyze(payload)
  def self.health = new.health

  # A chat turn calls out to the LLM provider and may make several tool round-trips
  # back to Core, so allow generous time. `auth` is the caller's Authorization
  # header, forwarded so the AI service can read Core back as that same user.
  def chat(payload, auth: nil)
    headers = { "Content-Type" => "application/json" }
    headers["Authorization"] = auth if auth.present?
    post("/chat", payload, headers: headers, timeout: 120)
  end

  # Streaming chat: proxies the AI service's newline-delimited JSON event stream,
  # yielding each raw chunk to the caller (the controller writes them to the client
  # via ActionController::Live). Uses Net::HTTP directly for true streaming —
  # HTTParty buffers the body. Generous read timeout: a turn may make several tool
  # round-trips on top of the LLM call.
  def chat_stream(payload, auth: nil)
    uri = URI("#{ENV.fetch('AI_SERVICE_URL', 'http://localhost:8001')}/chat/stream")
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = 10
    http.read_timeout = 300

    request = Net::HTTP::Post.new(uri)
    request["Content-Type"] = "application/json"
    request["Authorization"] = auth if auth.present?
    request.body = payload.to_json

    http.request(request) do |response|
      raise Error, "AI service returned #{response.code}" unless response.code.to_i == 200

      response.read_body { |chunk| yield chunk }
    end
  rescue SocketError, Errno::ECONNREFUSED, Net::OpenTimeout, Net::ReadTimeout, EOFError => e
    raise Error, "AI service unreachable: #{e.message}"
  end

  # One-shot narrative over engine-computed facts (Compare tab's AI analysis).
  def analyze(payload)
    post("/analyze", payload, headers: { "Content-Type" => "application/json" }, timeout: 90)
  end

  # Liveness ping — verifies connectivity to the AI service container.
  def health
    get("/health")
  end

  private

  def get(path)
    handle { self.class.get(path) }
  end

  def post(path, payload, headers: { "Content-Type" => "application/json" }, timeout: nil)
    handle do
      opts = { body: payload.to_json, headers: headers }
      opts[:timeout] = timeout if timeout
      self.class.post(path, **opts)
    end
  end

  def handle
    response = yield
    raise Error, "AI service returned #{response.code}" unless response.success?

    response.parsed_response
  rescue HTTParty::Error, SocketError, Errno::ECONNREFUSED,
         Net::OpenTimeout, Net::ReadTimeout => e
    raise Error, "AI service unreachable: #{e.message}"
  end
end
