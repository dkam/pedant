require "openssl"
require "socket"

# One certificate check (ADR 0043): a TLS handshake with host:port (443 if no
# port is given), verified as a browser would, and how long until the
# certificate expires. Up with time to spare, warn within warn_within, down
# within down_within. A certificate that fails to verify, and a host that
# can't be reached, are down.
#
# It watches the certificate, not the service: an http monitor on the same
# site is what says the site is down.
class Uptime::TlsCheck
  # Swappable so tests needn't reach the network, like TcpCheck.dial.
  mattr_accessor :dial, default: ->(host, port, timeout) { Socket.tcp(host, port, connect_timeout: timeout) }
  # The CAs a certificate must chain to: the system's, as for HttpCheck.
  # Swappable so tests can trust a CA of their own.
  mattr_accessor :cert_store, default: -> { OpenSSL::X509::Store.new.tap(&:set_default_paths) }

  DEFAULT_PORT = 443

  def initialize(target:, timeout:, options:)
    @host, @port = split(target)
    @timeout = timeout
    @warn_within = options.fetch("warn_within", 14.days.to_i)
    @down_within = options.fetch("down_within", 7.days.to_i)
  end

  def call
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expires_at = handshake
    latency_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round

    left = expires_at - Time.current
    status = if left <= @down_within then "down"
    elsif left <= @warn_within then "warn"
    else "up"
    end
    Uptime::Result.new(status: status, latency_ms: latency_ms, message: "Certificate expires #{within(left)}, on #{expires_at.utc.to_date.iso8601}")
  rescue Errno::ETIMEDOUT, IO::TimeoutError
    down "Timed out after #{@timeout}s"
  rescue Errno::ECONNREFUSED
    down "Connection refused"
  rescue OpenSSL::SSL::SSLError => error
    down "TLS: #{error.message}"
  rescue SocketError, SystemCallError, IOError => error
    down error.message.presence || error.class.name
  end

  private
    # The peer certificate's expiry, once it has verified against the CAs
    # and the host name.
    def handshake
      socket = dial.call(@host, @port, @timeout)
      socket.timeout = @timeout

      context = OpenSSL::SSL::SSLContext.new
      context.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER, verify_hostname: true, cert_store: cert_store.call)
      tls = OpenSSL::SSL::SSLSocket.new(socket, context)
      tls.sync_close = true
      tls.hostname = @host # SNI, and the name verified
      tls.connect
      tls.peer_cert.not_after
    ensure
      tls ? tls.close : socket&.close
    end

    # "booko.com.au" → ["booko.com.au", 443]; "[2a01:4f8::1]:8443" → ["2a01:4f8::1", 8443]
    def split(target)
      if (match = Source::HOST_PORT.match(target))
        [ target.rpartition(":").first.delete_prefix("[").delete_suffix("]"), Integer(match[1]) ]
      else
        [ target, DEFAULT_PORT ]
      end
    end

    def within(seconds)
      days = (seconds / 1.day).floor
      days >= 1 ? "in #{days} #{"day".pluralize(days)}" : "within a day"
    end

    def down(message)
      Uptime::Result.new(status: "down", message: message)
    end
end
