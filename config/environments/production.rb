require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Turn on fragment caching in view templates.
  config.action_controller.perform_caching = true

  # Cache assets for far-future expiry since they are all digest stamped.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Store uploaded files on the local file system (see config/storage.yml for options).
  config.active_storage.service = :local

  # Assume all access to the app is happening through a SSL-terminating reverse proxy.
  config.assume_ssl = true

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  config.force_ssl = true

  # Skip http-to-https redirect for the default health check endpoint.
  # config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Log to STDOUT with the current request id as a default log tag.
  config.log_tags = [ :request_id ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)

  # Change to "debug" to log everything (including potentially personally-identifiable information!)
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Shared Redis cache (web + worker), so background warm-up jobs fill what the
  # API serves and caches survive deploys. Own db (1) — Sidekiq lives in db 0
  # with noeviction; every entry here carries a TTL. Falls back to memory when
  # REDIS_URL is unset (e.g. asset precompile).
  if ENV["REDIS_URL"].present?
    cache_url = ENV["REDIS_URL"].sub(%r{/\d+\z}, "").chomp("/") + "/1"
    config.cache_store = :redis_cache_store, {
      url: cache_url, namespace: "aumora", expires_in: 1.day,
      pool: { size: ENV.fetch("RAILS_MAX_THREADS", 5).to_i + 6 },
      connect_timeout: 2, read_timeout: 2, write_timeout: 2, reconnect_attempts: 1,
      error_handler: ->(method:, returning:, exception:) {
        Rails.logger.warn("Rails.cache #{method} failed: #{exception.class}: #{exception.message}")
      }
    }
  end

  # Gzip JSON responses (look-through/ETF holdings payloads are large), but never
  # the NDJSON chat stream: it must reach the client chunk by chunk.
  config.middleware.use Rack::Deflater,
    if: ->(env, _status, headers, _body) {
      !env["PATH_INFO"].to_s.include?("/stream") &&
        !headers["content-type"].to_s.include?("ndjson") &&
        !headers["content-type"].to_s.include?("event-stream")
    }

  # Replace the default in-process and non-durable queuing backend for Active Job.
  # config.active_job.queue_adapter = :resque

  config.action_mailer.perform_deliveries = false

  # Allow hosts configured via env var (comma-separated).
  if ENV["RAILS_HOSTS"].present?
    ENV["RAILS_HOSTS"].split(",").each { |host| config.hosts << host.strip }
  end

  # Trust internal service-to-service calls on the Docker network. The AI service
  # reaches Core for tool callbacks as http://web (its CORE_BASE_URL), so the Host
  # header is the bare service name — allow it, or host authorization 403s every
  # tool call. Only reachable on the internal `coolify` network, never publicly.
  config.hosts << "web"

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Enable DNS rebinding protection and other `Host` header attacks.
  # config.hosts = [
  #   "example.com",     # Allow requests from example.com
  #   /.*\.example\.com/ # Allow requests from subdomains like `www.example.com`
  # ]
  #
  # Skip DNS rebinding protection for the default health check endpoint.
  config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end
