namespace :pedant do
  desc "Make a push monitor token: the token goes in the job, its digest in monitors.yml (ADR 0016)"
  task :push_token do
    require "securerandom"
    require "digest"

    token = SecureRandom.urlsafe_base64(24)
    puts <<~TEXT
      In monitors.yml (the digest; safe to commit):

          push: sha256:#{Digest::SHA256.hexdigest(token)}

      In the job (the token; Pedant doesn't keep it, so keep it with the job's secrets):

          curl -fsS "https://<pedant>/api/push/#{token}?status=up&msg=OK"
    TEXT
  end

  desc "Print the setup code, if setup is open"
  task setup_code: :environment do
    abort "Setup is closed: the owner can sign in." unless Setup.open?

    puts Setup.banner
  end

  desc "Remove the owner's password and sign them out; without OIDC this reopens /setup (ADR 0015)"
  task reset_password: :environment do
    users = User.with_password
    abort "No user has a password." if users.none?

    users.find_each(&:reset_password!)
    puts "Password removed, and every session signed out."
    puts Setup.open? ? Setup.banner : "OIDC is in use, so setup stays closed."
  end

  desc "Pedant was offline from FROM to TO (ISO 8601): record the downs it saw then as unknown (ADR 0041)"
  task :offline, %i[ from to ] => :environment do |_task, args|
    from, to = [ args[:from], args[:to] ].map do |time|
      ActiveSupport::TimeZone["UTC"].iso8601(time.to_s)
    rescue ArgumentError
      abort "Give the window as ISO 8601 times: bin/rails \"pedant:offline[2026-11-25T20:25Z,2026-11-25T21:17Z]\""
    end

    result = begin
      Uptime::OfflineWindow.new(from, to).apply!
    rescue ArgumentError => error
      abort error.message
    end

    if result.corrected.any?
      puts "Recorded as unknown, from #{from.utc.iso8601} to #{to.utc.iso8601}:"
      result.corrected.each { |key, counts| puts "  #{key}: #{counts[:state_changes]} state changes, #{counts[:checks]} checks" }
    else
      puts "Nothing went down from #{from.utc.iso8601} to #{to.utc.iso8601}, so nothing changed."
    end
    if result.skipped.any?
      puts "Left as they are, because they were still down when the window ended: #{result.skipped.join(", ")}"
    end
  end

  desc "Clear the OIDC provider and reopen /setup (ADR 0011). Users are kept."
  task reset_oidc: :environment do
    OidcProvider.delete_all
    OidcSession.delete_all
    User.find_each(&:rotate_session_token!)

    puts "OIDC settings cleared, and every session signed out. The owner is kept:"
    puts "sign back in with the same identity, or choose a password at setup."
    puts Setup.banner if Setup.open?
  end
end
