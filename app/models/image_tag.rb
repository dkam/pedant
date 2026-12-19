# What a registry last said about one image tag that runs somewhere in the
# fleet (ADR 0051): the image the tag points to now, and the newest releases
# like it. Only the latest answer, which asking again rebuilds. Whether a
# container is behind it is worked out when a page is read (Readout::Updates).
#
# newest_tag is the newest release in the tag's own major version, itself if
# that's the newest, and nil if its tag doesn't say which releases are newer.
# newest_major_tag is the newest release of a later major version, if any.
#
# checked_at is when the registry last answered. A failed check leaves the last
# answer, and says why in check_error.
class ImageTag < ApplicationRecord
  CHECK_EVERY = 1.day
  # Pedant's own, so it says within the hour that a newer Pedant is out (ADR
  # 0054).
  CHECK_OWN_EVERY = 1.hour
  RETRY_AFTER = 3.hours
  # Past this, the last answer says nothing about now.
  STALE_AFTER = 3.days

  # A commit's tag is never moved, and says nothing about what came after it.
  COMMIT = /\A(?:sha-)?[0-9a-f]{7,64}\z/

  class << self
    # Asks about each tag that runs and is due, and forgets the ones that don't
    # run any more. Nothing is asked while Pedant itself is offline: that says
    # nothing about a registry.
    def refresh
      running = Deployments::Running.new
      keys = running.hosts.flat_map(&:containers).select(&:running?).filter_map { |container| key_for(container) }.uniq
      find_each { |image_tag| image_tag.destroy! unless keys.include?(image_tag.key) }
      keys.each { |repository, tag| find_or_create_by!(repository: repository, tag: tag) }

      own = running.pedant&.then { |_host, containers| key_for(containers.first) }
      due = all.select { |image_tag| image_tag.due?(every: image_tag.key == own ? CHECK_OWN_EVERY : CHECK_EVERY) }
      return if due.empty? || !Uptime::Connectivity.online?

      due.group_by(&:repository).each do |repository, image_tags|
        registry = Registry.new(repository)
        image_tags.each { |image_tag| image_tag.ask(registry) }
      end
    end

    # The [repository, tag] a container runs, or nil if there's no registry to
    # ask about it: an image built on its host was never pulled by a digest.
    def key_for(container)
      image = Deployments::Image.parse(container.reference)
      [ image.repository, image.tag ] if image&.tag && container.digests.any?
    end
  end

  def key = [ repository, tag ]

  def due?(now = Time.current, every: CHECK_EVERY)
    attempted_at.nil? || attempted_at <= now - (check_error ? [ RETRY_AFTER, every ].min : every)
  end

  def ask(registry, now = Time.current)
    digest = registry.digest(tag)
    newest, newest_major = version ? version.newest_among(registry.tags) : nil
    update!(digest: digest, newest_tag: newest, newest_major_tag: newest_major, checked_at: now, attempted_at: now, check_error: nil)
  rescue Registry::Error => error
    update!(attempted_at: now, check_error: error.message)
  end

  def answered?(now = Time.current) = checked_at.present? && checked_at > now - STALE_AFTER

  # Whether its name can be moved to a newer release, as latest and 2-alpine
  # are. Then pointing to the same image is enough to be current.
  def floating? = !tag.match?(/\d\.\d/) && !tag.match?(COMMIT)

  private
    def version = @version ||= Version.parse(tag)
end
