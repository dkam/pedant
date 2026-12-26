# A stacks repo that monitors.yml files are read from (ADR 0016), and each
# host's desired deployments (ADR 0030, Deployments::Desired). It's a git URL
# and a branch, which Pedant clones into storage/ and fetches at every sync
# (ADR 0037), or a local checkout someone else keeps up to date (a path), for
# development and tests. Each sync records the commit it's at, which the
# deployments side reads (ADR 0032).
#
# An ssh source has a deploy key of its own, made here and encrypted, and the
# host keys pinned when it was added. A fetch that fails changes nothing, as
# a file that doesn't parse changes nothing. It records only when fetches
# started failing, which the heartbeat reads (ADR 0039).
#
# Syncing copies each entry's definition onto its monitor, and each status
# page's onto its StatusPage (ADR 0040). Nothing a broken file says is
# applied: a file that doesn't parse changes none of its monitors or pages and
# retires none, and an invalid entry keeps its last good definition. The
# errors are kept for the dashboard.
class Source < ApplicationRecord
  # At any depth, so a stack's file sits beside its compose file whatever the
  # repo's layout: <stack>/ or <host>/<stack>/. Hidden folders are skipped.
  FILES = "**/monitors.{yml,yaml}"
  TOP_LEVEL = %w[ monitors status_pages ].freeze
  KEY = /\A[a-z0-9][a-z0-9_-]*\z/
  KINDS = Uptime::Monitor::KINDS
  FIELDS = {
    "http" => %w[ name host interval timeout retries expect_status expect_body expect_json tls_verify value remind_every ],
    "tcp" => %w[ name host interval timeout retries remind_every ],
    "tls" => %w[ name host interval timeout retries remind_every warn_within down_within ],
    "push" => %w[ name host interval schedule timezone grace max_runtime value from reports remind_every ],
    # A reader judges another monitor's answer, so it has no interval or
    # timeout of its own (ADR 0052).
    "reads" => %w[ name host retries expect_body expect_json value remind_every ]
  }.freeze
  DEFAULTS = {
    "http" => { "interval" => 60, "timeout" => 10, "retries" => 1, "expect_status" => "200-299", "tls_verify" => true, "remind_every" => 86_400 },
    "tcp" => { "interval" => 60, "timeout" => 10, "retries" => 1, "remind_every" => 86_400 },
    # A certificate changes slowly: hourly is plenty (ADR 0043).
    "tls" => { "interval" => 3600, "timeout" => 10, "retries" => 1, "remind_every" => 86_400, "warn_within" => 1_209_600, "down_within" => 604_800 },
    "push" => { "grace" => 60, "remind_every" => 86_400 },
    "reads" => { "retries" => 1, "remind_every" => 86_400 }
  }.freeze
  MIN_INTERVAL = 20
  DIGEST = /\Asha256:[0-9a-f]{64}\z/
  # host:port, or [v6 address]:port.
  # Keys and array indexes joined with dots: queues.fetch.paused, workers.0.alive.
  JSON_PATH = /\A[^.]+(\.[^.]+)*\z/
  HOST_PORT = /\A(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\]):(\d+)\z/
  # A host on its own, for a tls monitor on port 443.
  HOST = /\A(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\])\z/
  VALUE_FIELDS = %w[ label unit warn_above warn_below down_above down_below forecast ].freeze
  # An http monitor's value also says where in the answer it is (ADR 0047).
  HTTP_VALUE_FIELDS = [ "json", *VALUE_FIELDS ].freeze
  FORECAST_FIELDS = %w[ reaches down_within warn_within ].freeze
  # 30s, 5m, 3h, 1d, or plain seconds.
  DURATION = /\A(\d+)\s*(s|m|h|d)\z/
  DURATION_UNITS = { "s" => 1, "m" => 60, "h" => 3600, "d" => 86_400 }.freeze

  # A host as .doco-cd.<host>.yml names it, for a monitor's host: (ADR 0056)
  # and a push monitor's reports:.
  FLEET_HOST = /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/

  # A status page (ADR 0040): its title, its own host, and its lines.
  PAGE_FIELDS = %w[ title host lines ].freeze
  HOST_NAME = /\A(?=.{1,253}\z)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/

  # A branch name git takes, and nothing it would read as an option or a range.
  BRANCH = %r{\A(?!-)(?!.*\.\.)(?!.*//)[A-Za-z0-9._/-]+(?<![./])\z}

  has_many :monitors, class_name: "Uptime::Monitor", dependent: :restrict_with_error
  # Copies of the file, so nothing observed goes with them.
  has_many :status_pages, dependent: :delete_all

  encrypts :deploy_key

  normalizes :path, with: ->(path) { path.strip.delete_suffix("/").presence || path.strip.presence }
  normalizes :url, :branch, :host_keys, with: ->(value) { value.strip.presence }

  validates :name, presence: true
  validate :path_or_url
  validate :path_is_a_directory, if: -> { path && will_save_change_to_path? }
  validate :url_is_fetchable, if: :remote?
  validates :branch, presence: true, format: { with: BRANCH, message: "isn't a branch name", allow_blank: true }, if: :remote?
  validate :host_keys_are_known_hosts_lines, if: -> { ssh? && host_keys && will_save_change_to_host_keys? }
  validate :pin_host_keys, if: :ssh?

  # The add form always sends a branch, even for a local checkout.
  before_validation { self.branch = nil unless remote? }
  before_save :make_deploy_key, if: -> { ssh? && deploy_key.blank? }

  # Where sources with a URL are cloned: storage/sources/<id>. Tests set
  # config.x.source_clones; unset, config.x gives empty options, not nil.
  def self.clones_root = Pathname(Rails.configuration.x.source_clones.presence || Rails.root.join("storage", "sources"))

  def remote? = url.present?
  def remote = Source::Remote.new(url)
  def ssh? = remote? && remote.ssh?

  # What's read: Pedant's own clone, or the local checkout.
  def directory = remote? ? self.class.clones_root.join(id.to_s).to_s : path

  def sync_error_list = sync_errors.to_s.lines(chomp: true)

  def checkout = Source::Checkout.new(directory)

  # "SHA256:09mp… (ED25519)", one for each pinned key, to check against the
  # fingerprints the forge publishes.
  def host_key_fingerprints = host_keys.to_s.lines.filter_map { |line| Source::Remote.fingerprint(line) }

  def sync!
    if remote?
      begin
        remote.fetch(directory, branch, deploy_key: deploy_key, host_keys: host_keys)
      rescue Source::Remote::Failed => error
        return update!(synced_at: Time.current, sync_errors: "Couldn't fetch #{branch} from #{url}: #{error.message}",
          fetch_failing_since: fetch_failing_since || Time.current)
      end
    end

    errors_found = []
    commit_sha, dirty = read_checkout
    entries, pages, unreadable = read_entries(errors_found)

    transaction do
      entries.each do |key, (definition, file)|
        monitor = monitors.find_or_initialize_by(key: key)
        monitor.assign_attributes(definition.merge(defined_in: file, retired_at: nil))
        monitor.next_check_at = monitor.due_after_sync(Time.current)
        monitor.save!
      end

      # Retire only what's gone from a file that was read cleanly.
      monitors.active.where.not(key: entries.keys + unreadable[:keys]).where.not(defined_in: unreadable[:files]).find_each do |monitor|
        monitor.update!(retired_at: Time.current)
      end unless unreadable[:all]

      sync_status_pages(pages, errors_found, unreadable) unless unreadable[:all]

      update!(synced_at: Time.current, sync_errors: errors_found.join("\n").presence, commit_sha: commit_sha, dirty: dirty,
        fetch_failing_since: nil)
    end
  end

  private
    def path_or_url
      errors.add(:base, "Give a git URL or a path to a checkout, not both") if path && url
      errors.add(:url, "can't be blank") unless path || url
    end

    def url_is_fetchable
      problem = remote.problem
      errors.add(:url, problem) if problem
    end

    def host_keys_are_known_hosts_lines
      lines = host_keys.lines.map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
      if lines.empty? || lines.any? { |line| Source::Remote.fingerprint(line).nil? }
        errors.add(:host_keys, "should be lines from known_hosts, as ssh-keyscan prints them")
      end
    end

    # Read once, when the source is added or its URL names another host, never
    # at a fetch. Keys the owner pasted are kept as they are.
    def pin_host_keys
      return if errors[:url].any? || errors[:host_keys].any?
      return if host_keys && !(will_save_change_to_url? && !will_save_change_to_host_keys? && host_moved?)

      self.host_keys = remote.scan_host_keys&.strip
      errors.add(:host_keys, "couldn't be read from #{remote.host_name}. Paste them from known_hosts instead") unless host_keys
    end

    def host_moved?
      url_in_database.nil? || Source::Remote.new(url_in_database).then { |was| !was.ssh? || was.host_name != remote.host_name }
    rescue URI::Error
      true
    end

    def make_deploy_key
      self.deploy_key, self.deploy_public_key = Source::Remote.generate_key("pedant #{name}")
    end

    def path_is_a_directory
      if path.blank? || !path.start_with?("/")
        errors.add(:path, "must be an absolute path")
      elsif !File.directory?(path)
        errors.add(:path, "isn't a directory Pedant can read")
      end
    end

    # The commit the checkout is at, and whether it has local changes, tracked
    # or not, since the sync reads every monitors.yml on disk. Nil and nil when
    # it isn't a git checkout, or git can't read it.
    def read_checkout
      commit_sha = checkout.head
      commit_sha ? [ commit_sha, checkout.dirty? ] : [ nil, nil ]
    end

    # Returns { key => [definition, file] }, { page key => [entry, file] }, and
    # what couldn't be read: whole files, files whose pages couldn't be, keys
    # whose entries were invalid, or everything.
    def read_entries(errors_found)
      entries = {}
      pages = {}
      tokens = {}
      reporters = {}
      unreadable = { all: false, files: [], page_files: [], keys: [] }

      if (problem = unreadable_checkout)
        errors_found << problem
        unreadable[:all] = true
        return [ entries, pages, unreadable ]
      end

      # Shallowest first, so the root file keeps a key it shares with a stack's.
      Dir.glob(FILES, base: directory).sort_by { |file| [ file.count("/"), file ] }.each do |file|
        found, found_pages = read_file(file, errors_found, unreadable)

        found_pages&.each do |key, entry|
          key = key.to_s
          if pages.key?(key)
            errors_found << "#{file}: status page #{key} is already defined in #{pages[key].last}"
          else
            pages[key] = [ entry, file ]
          end
        end

        found&.each do |key, entry|
          key = key.to_s
          definition, problems = definition_for(key, entry)
          problems += token_problems(definition, tokens) + reporter_problems(definition, reporters) if problems.none? && definition[:kind] == "push"

          if entries.key?(key)
            errors_found << "#{file}: #{key} is already defined in #{entries[key].last}"
          elsif problems.any?
            errors_found << "#{file}: #{key}: #{problems.to_sentence}"
            unreadable[:keys] << key
          else
            entries[key] = [ definition, file ]
            if definition[:kind] == "push"
              tokens[definition[:target]] = key
              reporters[definition[:options]["reports"]] = key if definition[:options].key?("reports")
            end
          end
        end
      end

      # Once every file is read, since a reader's monitor may be in any of them.
      reader_problems(entries, unreadable).each do |key, problem|
        errors_found << "#{entries.delete(key).last}: #{key}: #{problem}"
        unreadable[:keys] << key
      end

      [ entries, pages, unreadable ]
    end

    # A reader reads an http monitor in this repo (ADR 0052): one this sync
    # read, or one kept as it was because its entry or file couldn't be.
    def reader_problems(entries, unreadable)
      entries.filter_map do |key, (definition, _file)|
        next unless definition[:kind] == "reads"

        read = definition[:target]
        kind = entries[read]&.first&.fetch(:kind) || kept_monitor(read, unreadable)&.kind
        if kind.nil? then [ key, "reads #{read}, which isn't a monitor in this repo" ]
        elsif kind != "http" then [ key, "reads #{read}, a #{kind} monitor: only an http monitor's answer can be read" ]
        end
      end
    end

    # An active monitor this sync leaves as it was, because its entry or its
    # whole file couldn't be read.
    def kept_monitor(key, unreadable)
      monitor = monitors.active.find_by(key: key)
      monitor if monitor && (unreadable[:keys].include?(key) || unreadable[:files].include?(monitor.defined_in))
    end

    # Why the checkout can't be read at all, if it can't. An empty directory
    # counts: it's a mount whose checkout is gone, not a repo with every
    # monitor removed. Docker makes a missing one, empty, as the container
    # starts, and a checkout deleted under a running container leaves its
    # mount empty. A repo retires all its monitors with a file that says so.
    def unreadable_checkout
      if !File.directory?(directory)
        "Can't read #{directory}: no such directory"
      elsif Dir.empty?(directory)
        "#{directory} is empty, so nothing changed: is the checkout there, and mounted?"
      end
    rescue SystemCallError => error
      "Can't read #{directory}: #{error.message}"
    end

    # A file's monitors and status pages. An unknown key at the top, such as
    # status_page: for status_pages:, is an error, and the file's pages are
    # kept as they were rather than retired; its monitors are still read.
    def read_file(file, errors_found, unreadable)
      document = YAML.safe_load_file(File.join(directory, file)) || {}
      found = document.is_a?(Hash) ? (document["monitors"] || {}) : nil
      raise Psych::Exception, "expected a 'monitors:' map at the top" unless found.is_a?(Hash)

      unknown = document.keys.map(&:to_s) - TOP_LEVEL
      if unknown.any?
        errors_found << "#{file}: unknown top-level #{"key".pluralize(unknown.size)} #{unknown.join(", ")}; a monitors.yml has monitors: and status_pages:"
        unreadable[:page_files] << file
      end

      pages = document["status_pages"] || {}
      unless pages.is_a?(Hash)
        errors_found << "#{file}: status_pages should be a map of each page's key to its title, host and lines"
        unreadable[:page_files] << file
        pages = {}
      end
      [ found, pages ]
    rescue Psych::Exception, SystemCallError => error
      errors_found << "#{file}: #{error.message}"
      unreadable[:files] << file
      nil
    end

    # Copies each valid page onto its StatusPage. An invalid one keeps its last
    # good definition, and one gone from a file that was read cleanly goes.
    # Monitors are synced first, so a line can name one added in the same
    # commit.
    def sync_status_pages(pages, errors_found, unreadable)
      monitor_keys = monitors.active.pluck(:key).to_set
      valid = {}
      pages.each do |key, (entry, file)|
        definition, problems = status_page_definition(key, entry, monitor_keys)
        if problems.any?
          errors_found << "#{file}: status page #{key}: #{problems.to_sentence}"
        else
          valid[key] = definition.merge(defined_in: file)
        end
      end

      # First, so a host a removed page had can be taken in the same commit.
      status_pages.where.not(key: pages.keys).where.not(defined_in: unreadable[:files] + unreadable[:page_files]).delete_all

      claimed = {}
      accepted = valid.select do |key, definition|
        problems = status_page_taken(key, definition[:host], valid, claimed)
        errors_found << "#{definition[:defined_in]}: status page #{key}: #{problems.to_sentence}" if problems.any?
        claimed[definition[:host]] = key if problems.none? && definition[:host]
        problems.none?
      end

      # A host moving between this repo's pages is let go before it's taken,
      # so the unique index never sees it twice.
      status_pages.where(key: accepted.keys).where.not(host: nil).each do |page|
        page.update_columns(host: nil) if page.host != accepted[page.key][:host]
      end
      accepted.each do |key, definition|
        transaction(requires_new: true) { status_pages.find_or_initialize_by(key: key).update!(definition) }
      rescue ActiveRecord::RecordNotUnique
        errors_found << "#{definition[:defined_in]}: status page #{key}: host #{definition[:host]} is already another page's"
      end
      status_pages.reset
    end

    def status_page_definition(key, entry, monitor_keys)
      return [ nil, [ "not a valid key (lowercase letters, digits, - and _)" ] ] unless key.match?(KEY)
      return [ nil, [ "should be a map of title, host and lines" ] ] unless entry.is_a?(Hash)

      entry = entry.transform_keys(&:to_s)
      problems = []
      unknown = entry.keys - PAGE_FIELDS
      problems << "unknown #{"field".pluralize(unknown.size)} #{unknown.join(", ")}" if unknown.any?

      title = entry.fetch("title") { key.titleize }
      problems << "title must be text" unless title.is_a?(String) && title.strip.present?
      host = entry["host"]
      if entry.key?("host") && !(host.is_a?(String) && host.strip.downcase.match?(HOST_NAME))
        problems << "host must be a host name, such as status.example.com"
      end

      lines = entry["lines"]
      if lines.is_a?(Hash) && lines.any?
        lines = lines.to_h { |name, members| [ name.to_s.strip, members.is_a?(String) ? [ members ] : members ] }
        lines.each { |name, members| problems.concat line_problems(name, members, monitor_keys) }
      else
        problems << "needs lines: each line's name, and the monitors it rolls up"
      end
      return [ nil, problems ] if problems.any?

      [ { title: title.strip, host: host&.strip&.downcase, lines: lines.map { |name, members| { "name" => name, "monitors" => members.uniq } } }, [] ]
    end

    def line_problems(name, members, monitor_keys)
      return [ "a line needs a name" ] if name.empty?
      return [ "line #{name} should list monitor keys, such as [website]" ] unless members.is_a?(Array) && members.any? && members.all?(String)

      missing = members.reject { |member| monitor_keys.include?(member) }
      missing.any? ? [ "line #{name} names #{missing.to_sentence}, which #{missing.one? ? "isn't a monitor" : "aren't monitors"} in this repo" ] : []
    end

    # A page's key is its URL, and its host shows only it, so both are its
    # alone across every source. A host this repo's page has is free only if
    # this sync gives that page another; one an invalid page keeps, it keeps.
    def status_page_taken(key, host, valid, claimed)
      if (other = StatusPage.where(key: key).where.not(source_id: id).includes(:source).first)
        return [ "is already a status page in #{other.source.name}" ]
      end
      return [] unless host
      return [ "host #{host} is already page #{claimed[host]}'s" ] if claimed[host]

      holder = StatusPage.where(host: host).where.not(key: key).includes(:source).first
      if holder.nil? then []
      elsif holder.source_id != id then [ "host #{host} is already #{holder.source.name}'s page" ]
      elsif valid.key?(holder.key) && valid[holder.key][:host] != host then []
      else [ "host #{host} is already page #{holder.key}'s" ]
      end
    end

    def definition_for(key, entry)
      return [ nil, [ "not a valid key (lowercase letters, digits, - and _)" ] ] unless key.match?(KEY)
      return [ nil, [ "should be a map of settings" ] ] unless entry.is_a?(Hash)

      entry = entry.transform_keys(&:to_s)
      kinds = KINDS & entry.keys
      return [ nil, [ "needs one of #{KINDS.join(", ")}" ] ] if kinds.size != 1

      kind = kinds.first
      problems = []
      unknown = entry.keys - FIELDS.fetch(kind) - [ kind ]
      problems << "unknown #{"field".pluralize(unknown.size)} for a #{kind} monitor: #{unknown.join(", ")}" if unknown.any?

      settings = DEFAULTS.fetch(kind).merge(entry)
      %w[ interval timeout grace max_runtime remind_every warn_within down_within ].each { |field| settings[field] = seconds(settings[field]) if settings.key?(field) }
      settings["remind_every"] = nil if entry["remind_every"] == "never"
      settings["value"] = with_forecast_in_seconds(settings["value"]) if settings.key?("value")
      settings["from"] = Array.wrap(settings["from"]).map { |source| source.to_s.strip } if settings["from"].is_a?(String) || settings["from"].is_a?(Array)
      target = entry[kind].to_s
      problems.concat case kind
      when "http" then http_problems(target, settings)
      when "tcp" then tcp_problems(target, settings)
      when "tls" then tls_problems(target, settings)
      when "push" then push_problems(target, entry, settings)
      when "reads" then reads_problems(target, settings)
      end
      problems.concat host_problems(settings) if settings.key?("host")
      problems << "remind_every must be a duration of at least 5 minutes, or never" unless settings["remind_every"].nil? || (settings["remind_every"].is_a?(Integer) && settings["remind_every"] >= 300)

      definition = {
        name: entry["name"].presence&.to_s || key.titleize,
        kind: kind, target: target,
        interval: settings["interval"],
        timeout: settings.fetch("timeout", 0), retries: settings.fetch("retries", 0), grace: settings.fetch("grace", 0),
        options: settings.slice("expect_status", "expect_body", "expect_json", "tls_verify", "schedule", "timezone", "max_runtime", "value", "from", "host", "reports", "remind_every", "warn_within", "down_within")
      }
      [ definition, problems ]
    end

    # The host a monitor is about (ADR 0056). One that reports a host's
    # containers is about that host already, so it can't name another.
    def host_problems(settings)
      host, reported = settings.values_at("host", "reports")
      if !(host.is_a?(String) && host.match?(FLEET_HOST)) then [ "host must be the name of the host it's about, such as misc01" ]
      elsif reported && reported != host then [ "host is #{host}, but it reports #{reported}" ]
      else []
      end
    end

    def http_problems(target, settings)
      problems = []
      problems << "http must be an http:// or https:// URL" unless web_url?(target)
      problems.concat timing_problems(settings)
      problems << "expect_status must look like 200-299, 401" unless settings["expect_status"].to_s.match?(/\A\s*\d{3}(-\d{3})?(\s*,\s*\d{3}(-\d{3})?)*\s*\z/)
      problems << "tls_verify must be true or false" unless [ true, false ].include?(settings["tls_verify"])
      problems + body_problems(settings)
    end

    # A reader (ADR 0052): the key of the monitor whose answer it reads, which
    # #reader_problems checks once every file is read, and what it reads.
    def reads_problems(target, settings)
      problems = []
      problems << "reads must be the key of an http monitor in this repo" unless target.match?(KEY)
      problems.concat whole_numbers(settings, %w[ retries ])
      if (settings.keys & %w[ expect_body expect_json value ]).empty?
        problems << "a reader needs value:, expect_json: or expect_body:, to say what it reads in the answer"
      end
      problems + body_problems(settings)
    end

    # What an http monitor, or a reader, expects of an answer's body.
    def body_problems(settings)
      problems = []
      problems << "expect_body must be the text to find" if settings.key?("expect_body") && !(settings["expect_body"].is_a?(String) && settings["expect_body"].present?)
      problems.concat expect_json_problems(settings["expect_json"]) if settings.key?("expect_json")
      problems.concat http_value_problems(settings["value"]) if settings.key?("value")
      problems
    end

    def http_value_problems(value)
      problems = value_problems(value, fields: HTTP_VALUE_FIELDS)
      if value.is_a?(Hash) && !(value["json"].is_a?(String) && value["json"].match?(JSON_PATH))
        problems << "value needs json: where in the answer its number is, as keys joined with dots, such as queues.fetch.waiting"
      end
      problems
    end

    def expect_json_problems(expected)
      return [ "expect_json should be a map of paths to values, such as queue_status: healthy" ] unless expected.is_a?(Hash) && expected.any?

      expected.filter_map do |path, value|
        if !path.to_s.match?(JSON_PATH)
          "expect_json path #{path.to_s.inspect} should be keys joined with dots, such as queues.fetch.paused"
        elsif !(value.nil? || value.is_a?(String) || value.is_a?(Numeric) || [ true, false ].include?(value))
          "expect_json #{path} should be a single value; write a nested key as #{path}.<key>"
        end
      end
    end

    def tcp_problems(target, settings)
      problems = []
      if (match = HOST_PORT.match(target))
        problems << "tcp port must be between 1 and 65535" unless match[1].to_i.between?(1, 65_535)
      else
        problems << "tcp must be host:port, such as pg01:5432"
      end
      problems + timing_problems(settings)
    end

    def tls_problems(target, settings)
      problems = []
      if (match = HOST_PORT.match(target))
        problems << "tls port must be between 1 and 65535" unless match[1].to_i.between?(1, 65_535)
      elsif !target.match?(HOST)
        problems << "tls must be a host, or host:port, such as example.com"
      end
      %w[ warn_within down_within ].each do |name|
        problems << "#{name} must be a duration, such as 14d" unless settings[name].is_a?(Integer) && settings[name].positive?
      end
      if problems.none? && settings["warn_within"] <= settings["down_within"]
        problems << "warn_within must be longer than down_within"
      end
      problems + timing_problems(settings)
    end

    # The interval, timeout and retries of an active check.
    def timing_problems(settings)
      problems = whole_numbers(settings, %w[ interval timeout retries ])
      if problems.none?
        problems << "interval must be at least #{MIN_INTERVAL} seconds" if settings["interval"] < MIN_INTERVAL
        problems << "timeout must be at least 1 second and less than the interval" unless settings["timeout"].between?(1, settings["interval"] - 1)
      end
      problems
    end

    # The token is a credential, so the file holds only its digest (ADR 0016).
    def push_problems(target, entry, settings)
      problems = []
      problems << "push must be the token's digest, sha256: and 64 hex digits, not the token (bin/rails pedant:push_token makes both)" unless target.match?(DIGEST)

      if entry.key?("interval") == entry.key?("schedule")
        problems << "push needs an interval or a schedule, not both: when a push is expected"
      elsif entry.key?("schedule")
        problems.concat schedule_problems(settings["schedule"], settings["timezone"])
      else
        problems << "timezone only goes with a schedule" if entry.key?("timezone")
        problems.concat whole_numbers(settings, %w[ interval ])
        problems << "interval must be at least #{MIN_INTERVAL} seconds" if problems.none? && settings["interval"] < MIN_INTERVAL
      end

      problems.concat whole_numbers(settings, %w[ grace ])
      problems.concat whole_numbers(settings, %w[ max_runtime ]) if settings.key?("max_runtime")
      problems.concat value_problems(settings["value"]) if settings.key?("value")
      problems.concat from_problems(settings["from"]) if settings.key?("from")
      if settings.key?("reports") && !(settings["reports"].is_a?(String) && settings["reports"].match?(FLEET_HOST))
        problems << "reports must be the host whose containers it reports, such as misc01"
      end
      problems
    end

    # Where pushes may come from (ADR 0027): addresses, ranges, or tailnet.
    def from_problems(sources)
      return [ "from needs at least one address, range (such as 192.0.2.0/24) or tailnet" ] unless sources.is_a?(Array) && sources.any?

      sources.filter_map do |source|
        next if source == "tailnet"
        IPAddr.new(source)
        nil
      rescue IPAddr::Error
        "from #{source.inspect} isn't an address, a range (such as 192.0.2.0/24) or tailnet"
      end
    end

    def schedule_problems(schedule, timezone)
      return [ "a schedule needs a timezone, such as Australia/Sydney" ] if timezone.blank?
      return [ "timezone #{timezone} isn't a time zone Pedant knows" ] unless TZInfo::Timezone.all_identifiers.include?(timezone.to_s)
      return [ "schedule #{schedule.inspect} isn't a cron schedule (minute hour day month weekday)" ] unless Fugit.parse_cron("#{schedule} #{timezone}").is_a?(Fugit::Cron)
      []
    end

    def value_problems(value, fields: VALUE_FIELDS)
      return [ "value should be a map (label, unit, and limits)" ] unless value.is_a?(Hash)

      problems = []
      unknown = value.keys.map(&:to_s) - fields
      problems << "value has an unknown #{"setting".pluralize(unknown.size)} #{unknown.join(", ")}" if unknown.any?
      limits = value.slice(*VALUE_FIELDS.grep(/_/))
      limits.each { |name, limit| problems << "value #{name} must be a number" unless limit.is_a?(Numeric) }
      return problems if problems.any?

      problems.concat forecast_problems(value["forecast"]) if value.key?("forecast")
      problems << "value warn_above must be below down_above" if limits["warn_above"] && limits["down_above"] && limits["warn_above"] >= limits["down_above"]
      problems << "value warn_below must be above down_below" if limits["warn_below"] && limits["down_below"] && limits["warn_below"] <= limits["down_below"]
      problems
    end

    # A forecast (ADR 0023): the level the value heads for, and how soon
    # getting there is down or warn.
    def forecast_problems(forecast)
      return [ "value forecast should be a map (reaches, down_within, warn_within)" ] unless forecast.is_a?(Hash)

      problems = []
      unknown = forecast.keys.map(&:to_s) - FORECAST_FIELDS
      problems << "value forecast has an unknown #{"setting".pluralize(unknown.size)} #{unknown.join(", ")}" if unknown.any?
      if !forecast.key?("reaches") then problems << "value forecast needs reaches: the level it heads for, such as 0"
      elsif !forecast["reaches"].is_a?(Numeric) then problems << "value forecast reaches must be a number"
      end

      withins = forecast.slice("down_within", "warn_within")
      problems << "value forecast needs down_within or warn_within" if withins.empty?
      withins.each { |name, within| problems << "value forecast #{name} must be a duration, such as 3d" unless within.is_a?(Integer) && within.positive? }
      if problems.none? && withins.size == 2 && withins["warn_within"] <= withins["down_within"]
        problems << "value forecast warn_within must be longer than down_within"
      end
      problems
    end

    def with_forecast_in_seconds(value)
      return value unless value.is_a?(Hash) && value["forecast"].is_a?(Hash)

      forecast = value["forecast"].to_h { |name, setting| [ name, name.end_with?("_within") ? seconds(setting) : setting ] }
      value.merge("forecast" => forecast)
    end

    # A token must name one monitor, in this repo or any other source.
    def token_problems(definition, tokens)
      if (other = tokens[definition[:target]])
        [ "uses the same push token as #{other}" ]
      elsif (other = Uptime::Monitor.active.where(kind: "push", target: definition[:target]).where.not(source_id: id).includes(:source).first)
        [ "uses the same push token as #{other.key} in #{other.source.name}" ]
      else
        []
      end
    end

    # A host's containers are reported by one monitor, in this repo or any
    # other source (ADR 0046): two would take turns replacing each other's.
    def reporter_problems(definition, reporters)
      host = definition[:options]["reports"]
      if host.nil?
        []
      elsif (other = reporters[host])
        [ "reports #{host}, as #{other} already does" ]
      elsif (other = Uptime::Monitor.reporters.where.not(source_id: id).includes(:source).find { |monitor| monitor.reports == host })
        [ "reports #{host}, as #{other.key} in #{other.source.name} already does" ]
      else
        []
      end
    end

    # A duration as seconds, or the original (for the error) if it isn't one.
    def seconds(duration)
      match = DURATION.match(duration.to_s.strip) if duration.is_a?(String)
      match ? match[1].to_i * DURATION_UNITS.fetch(match[2]) : duration
    end

    def whole_numbers(settings, fields)
      fields.filter_map { |field| "#{field} must be a whole number" unless settings[field].is_a?(Integer) && settings[field] >= 0 }
    end

    def web_url?(target)
      uri = URI.parse(target)
      uri.is_a?(URI::HTTP) && uri.host.present?
    rescue URI::InvalidURIError
      false
    end
end
