require "test_helper"
require "socket"
require "openssl"

# Against a real TLS server on 127.0.0.1, with certificates made here and
# signed by a CA that only these tests trust.
class Uptime::TlsCheckTest < ActiveSupport::TestCase
  DIAL = Uptime::TlsCheck.dial
  STORE = Uptime::TlsCheck.cert_store

  setup do
    @ca_key = OpenSSL::PKey::EC.generate("prime256v1")
    @ca = certificate(subject: "Pedant test CA", key: @ca_key, issuer: nil, not_after: 1.year.from_now, ca: true)
    store = OpenSSL::X509::Store.new.tap { |s| s.add_cert(@ca) }
    Uptime::TlsCheck.cert_store = -> { store }
  end

  teardown do
    Uptime::TlsCheck.dial = DIAL
    Uptime::TlsCheck.cert_store = STORE
    @servers.to_a.each(&:close)
  end

  test "a certificate with time to spare is up, and says when it expires" do
    port = serve(expires_in: 60.days + 1.hour)

    result = check("localhost:#{port}")

    assert_equal "up", result.status
    assert_kind_of Integer, result.latency_ms
    assert_equal "Certificate expires in 60 days, on #{(60.days + 1.hour).from_now.utc.to_date.iso8601}", result.message
  end

  test "a certificate expiring within warn_within is warn: not a failure, and no alert" do
    port = serve(expires_in: 10.days + 1.hour)

    result = check("localhost:#{port}")

    assert_equal "warn", result.status
    assert_match(/\ACertificate expires in 10 days, on \d{4}-\d{2}-\d{2}\z/, result.message)
  end

  test "a certificate expiring within down_within is down, so it alerts" do
    port = serve(expires_in: 3.days + 1.hour)

    result = check("localhost:#{port}")

    assert_equal "down", result.status
    assert_match(/\ACertificate expires in 3 days/, result.message)
  end

  test "under a day left says so rather than 0 days" do
    port = serve(expires_in: 5.hours)

    assert_match(/\ACertificate expires within a day, on /, check("localhost:#{port}").message)
  end

  test "warn_within and down_within can be set per monitor" do
    port = serve(expires_in: 20.days + 1.hour)

    assert_equal "up", check("localhost:#{port}").status
    assert_equal "warn", check("localhost:#{port}", { "warn_within" => 30.days.to_i }).status
    assert_equal "down", check("localhost:#{port}", { "warn_within" => 60.days.to_i, "down_within" => 30.days.to_i }).status
  end

  test "an expired certificate is down, and says it has expired" do
    port = serve(expires_in: -1.day)

    result = check("localhost:#{port}")

    assert_equal "down", result.status
    assert_match(/expired/, result.message)
  end

  test "a certificate for another name is down" do
    port = serve(expires_in: 60.days, name: "other.example")

    result = check("localhost:#{port}")

    assert_equal "down", result.status
    assert_match(/hostname|match/i, result.message)
  end

  test "a certificate from a CA nobody trusts is down" do
    Uptime::TlsCheck.cert_store = -> { OpenSSL::X509::Store.new }
    port = serve(expires_in: 60.days)

    result = check("localhost:#{port}")

    assert_equal "down", result.status
    assert_match(/verify failed/, result.message)
  end

  test "a closed port is down: connection refused" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    server.close

    result = check("127.0.0.1:#{port}")

    assert_equal "down", result.status
    assert_equal "Connection refused", result.message
  end

  test "a server that never finishes the handshake is down when the timeout runs out" do
    server = TCPServer.new("127.0.0.1", 0)
    (@servers ||= []) << server
    Thread.new { server.accept rescue nil } # accepts, then says nothing

    result = check("127.0.0.1:#{server.addr[1]}", timeout: 1)

    assert_equal "down", result.status
    assert_equal "Timed out after 1s", result.message
  end

  test "a name that doesn't resolve is down, and says so" do
    Uptime::TlsCheck.dial = ->(*) { raise Socket::ResolutionError, "getaddrinfo: Name or service not known" }

    result = check("no-such-host.invalid")

    assert_equal "down", result.status
    assert_match(/not known/, result.message)
  end

  test "a target without a port is dialled on 443, and the timeout is passed on" do
    dialled = nil
    Uptime::TlsCheck.dial = ->(*args) { dialled = args; raise Errno::ECONNREFUSED }

    check("booko.com.au", timeout: 4)
    assert_equal [ "booko.com.au", 443, 4 ], dialled

    check("[2a01:4f8::1]:8443")
    assert_equal [ "2a01:4f8::1", 8443, 10 ], dialled
  end

  private
    def check(target, options = {}, timeout: 10)
      Uptime::TlsCheck.new(target: target, timeout: timeout, options: options).call
    end

    # A TLS server on 127.0.0.1 that finishes each handshake and hangs up.
    # Returns its port.
    def serve(expires_in:, name: "localhost")
      key = OpenSSL::PKey::EC.generate("prime256v1")
      context = OpenSSL::SSL::SSLContext.new
      context.cert = certificate(subject: name, key: key, issuer: [ @ca, @ca_key ], not_after: expires_in.from_now, san: name)
      context.key = key

      tcp = TCPServer.new("127.0.0.1", 0)
      server = OpenSSL::SSL::SSLServer.new(tcp, context)
      (@servers ||= []) << server
      Thread.new do
        loop do
          socket = server.accept
          socket.close
        rescue OpenSSL::SSL::SSLError, IOError, SystemCallError
          break if tcp.closed?
        end
      end
      tcp.addr[1]
    end

    def certificate(subject:, key:, issuer:, not_after:, ca: false, san: nil)
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = SecureRandom.random_number(2**64)
      cert.subject = OpenSSL::X509::Name.new([ [ "CN", subject ] ])
      cert.issuer = issuer ? issuer.first.subject : cert.subject
      cert.public_key = key
      cert.not_before = [ not_after - 1.day, 30.days.ago ].min
      cert.not_after = not_after
      extensions = OpenSSL::X509::ExtensionFactory.new
      extensions.subject_certificate = cert
      extensions.issuer_certificate = issuer ? issuer.first : cert
      if ca
        cert.add_extension extensions.create_extension("basicConstraints", "CA:TRUE", true)
        cert.add_extension extensions.create_extension("keyUsage", "keyCertSign, cRLSign", true)
      else
        cert.add_extension extensions.create_extension("subjectAltName", "DNS:#{san}")
      end
      cert.sign(issuer ? issuer.last : key, OpenSSL::Digest.new("SHA256"))
      cert
    end
end
