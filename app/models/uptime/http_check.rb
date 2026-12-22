require "net/http"

# One HTTP check: GET the target, follow redirects, and compare the final
# status with what the monitor expects. With expect_body or expect_json, the
# body of a good answer is checked too (Kuma's keyword and json-query monitors).
# With a value, a number is read from it (ADR 0047), for the monitor to judge.
# Uptime::BodyCheck does both.
#
# With keep_answer, a good answer is kept after the check, for the monitors
# that read it (ADR 0052).
class Uptime::HttpCheck
  MAX_REDIRECTS = 5
  # Only read when a body check or a reader needs it, and never past this.
  MAX_BODY = 1.megabyte

  # An answer whose status was good: its body, and what the monitor's own
  # expect_body or expect_json found wrong with it (nil if nothing).
  Answer = Data.define(:body, :problem)

  # The answer, after #call: nil unless keep_answer, or if the status wasn't good.
  attr_reader :answer

  def initialize(target:, timeout:, options:, keep_answer: false)
    @target = target
    @timeout = timeout
    @expect = parse_expected(options.fetch("expect_status", "200-299"))
    @tls_verify = options.fetch("tls_verify", true)
    @body_check = Uptime::BodyCheck.new(options)
    @keep_answer = keep_answer
  end

  def call
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    response, body = fetch(URI(@target))
    latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
    status = response.code.to_i

    if @expect.none? { |range| range.cover?(status) }
      problem = "HTTP #{status}"
    else
      problem = @body_check.problem(body)
      @answer = Answer.new(body: body, problem: problem) if @keep_answer
      # Read even when the body is wrong some other way, so its history has
      # no gap.
      value, value_problem = @body_check.value(body) if @body_check.value?
      problem ||= value_problem
    end

    Uptime::Result.new(status: problem ? "down" : "up", latency_ms: latency_ms, message: problem, value: value)
  rescue BodyTooLarge
    down "Body larger than #{MAX_BODY / 1.megabyte} MB"
  rescue TooManyRedirects
    down "More than #{MAX_REDIRECTS} redirects"
  rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error
    down "Timed out after #{@timeout}s"
  rescue Errno::ECONNREFUSED
    down "Connection refused"
  rescue OpenSSL::SSL::SSLError => error
    down "TLS: #{error.message}"
  rescue SocketError, SystemCallError, IOError, Net::HTTPBadResponse, URI::Error => error
    down error.message.presence || error.class.name
  end

  private
    class TooManyRedirects < StandardError; end
    class BodyTooLarge < StandardError; end

    # The final response, and its body if a body check needs it.
    def fetch(uri, redirects = 0)
      body = nil
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
          verify_mode: @tls_verify ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE,
          open_timeout: @timeout, read_timeout: @timeout, write_timeout: @timeout, ssl_timeout: @timeout) do |http|
        http.request(Net::HTTP::Get.new(uri, "User-Agent" => "Pedant/#{Pedant::VERSION}")) do |response|
          body = read_body(response) if @keep_answer || @body_check.reads_body?
        end
      end

      return [ response, body ] unless response.is_a?(Net::HTTPRedirection) && response["Location"].present?
      raise TooManyRedirects if redirects >= MAX_REDIRECTS

      fetch(uri.merge(response["Location"]), redirects + 1)
    end

    # Reads the body in chunks, giving up past MAX_BODY.
    def read_body(response)
      body = +""
      response.read_body do |chunk|
        body << chunk
        raise BodyTooLarge if body.bytesize > MAX_BODY
      end
      body
    end

    def down(message)
      Uptime::Result.new(status: "down", message: message)
    end

    # "200-299, 401" → [200..299, 401..401]
    def parse_expected(spec)
      spec.to_s.split(",").map do |part|
        low, high = part.strip.split("-", 2).map { |n| Integer(n) }
        low..(high || low)
      end
    end
end
