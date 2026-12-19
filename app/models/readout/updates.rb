# What's newer than what runs (ADR 0051), from what each registry last said
# (ImageTag). It's worked out here, against the hosts' reports, so a deploy
# shows without waiting for the next check. The pages ask about one service's
# containers at a time; list_updates over MCP asks about all of them (ADR 0053).
class Readout::Updates
  # release and major are ImageTag::Version: the newest in the major version
  # that runs, and in a later one. rebuilt is the tag, when it now points to
  # another image than the one that runs. unknown is why Pedant can't say, and
  # is never left out: "can't tell" mustn't read as "current". checked_at is
  # when the registry last answered about the tag, if it ever has.
  Update = Data.define(:release, :major, :rebuilt, :unknown, :checked_at) do
    def initialize(release: nil, major: nil, rebuilt: nil, unknown: nil, checked_at: nil) = super
  end

  # Where an image runs: one service on one host, and its containers that run
  # it. stack is the Compose project for what no deploy file declares, or nil
  # for what Compose didn't start, and then source and working_dir are nil.
  Place = Data.define(:host, :stack, :source, :working_dir, :service, :containers) do
    def reference = containers.first.reference
  end

  # How list_updates sorts images, and counts them: each under the first of
  # these that applies.
  KINDS = %i[ release rebuilt major unknown current ].freeze

  # Pedant's own image (ADR 0054): the host and the image it runs as, and
  # what's newer, nil if it's current.
  OwnImage = Data.define(:host, :image, :update)
  NOT_FOUND = "No host that reports runs this revision of Pedant"

  def initialize(now: Time.current)
    @now = now
  end

  # For containers that run one image. Nil if it's current, if none of them
  # runs, or if they don't all run the same one, as while a deploy is going on.
  def for(containers)
    running = containers.select(&:running?)
    return unless running.map(&:reference).uniq.one?

    key = ImageTag.key_for(running.first) or return Update.new(unknown: no_key(running.first))
    image_tag = image_tags[key]
    return Update.new(unknown: unanswered(image_tag), checked_at: image_tag&.checked_at) unless image_tag&.answered?(@now)

    compare(image_tag, running)
  end

  # Pedant's own (ADR 0054), found among what the hosts report by its revision
  # label, and asked about as any other. When no host that reports runs it,
  # Pedant can't tell, and says so.
  def pedant(running: Deployments::Running.new)
    host, containers = running.pedant
    return OwnImage.new(host: nil, image: nil, update: Update.new(unknown: NOT_FOUND)) unless host

    OwnImage.new(host: host, image: containers.first.reference, update: self.for(containers))
  end

  # An update's fields, as list_updates and about give them, or nil for none.
  # A release is its whole tag, as a compose file names it: 6.84.0-alpine, not
  # 6.84.0.
  def self.fields(update)
    update && { release: update.release&.tag, major: update.major&.tag, rebuilt: update.rebuilt.present?,
                unknown: update.unknown, checked_at: Readout.iso(update.checked_at) }
  end

  # list_updates over MCP (ADR 0053): each image that runs on a host that
  # reports, with what's newer and where it runs. An update is a fact about a
  # tag, and one pull request acts on it in every stack that runs it, so it's
  # said once. A current image is counted and left out, and "can't tell" never
  # is, so an empty list can't read as "nothing was checked". A host that
  # doesn't report is named, so that what it runs isn't read as current either.
  def to_h(host: nil, deployments: Readout::Deployments.new)
    hosts = host ? [ deployments.find_host(host) ] : deployments.hosts
    images = hosts.flat_map { |shown| places_on(shown) }
      .group_by { |place| ImageTag.key_for(place.containers.first) || place.reference }.values
      .map { |places| places.map { |place| [ place, self.for(place.containers) ] } }
      .map { |found| [ kind_of(found.filter_map(&:last)), found ] }
    {
      counts: KINDS.index_with { |kind| images.count { |image_kind, _found| image_kind == kind } },
      not_reporting: hosts.reject(&:reporting?).map(&:name),
      updates: images.reject { |kind, _found| kind == :current }
        .sort_by { |kind, found| [ KINDS.index(kind), found.first.first.reference.split("/").last, found.first.first.reference ] }
        .map { |_kind, found| image_to_h(found) }
    }
  end

  private
    def image_tags = @image_tags ||= ImageTag.all.index_by(&:key)

    # One for each image each service runs: usually one, and two while a
    # deploy is going on. Stopped containers run nothing.
    def places_on(host)
      declared = host.stacks.flat_map do |stack|
        stack.services.flat_map do |service|
          by_image(service.containers).map do |containers|
            Place.new(host: host.name, stack: stack.name, source: stack.source.name, working_dir: stack.working_dir, service: service.name, containers: containers)
          end
        end
      end
      undeclared = host.undeclared.flat_map do |project, containers|
        containers.group_by { |container| container.service || container.name }.flat_map do |service, theirs|
          by_image(theirs).map { |containers| Place.new(host: host.name, stack: project, source: nil, working_dir: nil, service: service, containers: containers) }
        end
      end
      (declared + undeclared).sort_by { |place| [ place.stack ? 0 : 1, place.stack.to_s, place.service ] }
    end

    def by_image(containers) = containers.select(&:running?).group_by(&:reference).values

    # The updates for one image's places, leaving out the current ones. A newer
    # release, a later major version and why Pedant can't tell are the tag's,
    # and the same wherever it runs. Whether it was rebuilt is each host's.
    def kind_of(updates)
      if updates.empty? then :current
      elsif updates.any?(&:release) then :release
      elsif updates.any?(&:rebuilt) then :rebuilt
      elsif updates.any?(&:major) then :major
      else :unknown
      end
    end

    # Each field named, as in every readout. A release is its whole tag, as a
    # compose file names it: 6.84.0-alpine, not 6.84.0. A place's source and
    # working_dir say where the compose file a pull request would change is.
    def image_to_h(found)
      updates = found.filter_map(&:last)
      {
        image: found.first.first.reference,
        version: found.flat_map { |place, _update| place.containers }.filter_map { |container| container.version.presence }.uniq.join(", ").presence,
        release: updates.filter_map(&:release).first&.tag,
        major: updates.filter_map(&:major).first&.tag,
        unknown: updates.filter_map(&:unknown).first,
        checked_at: Readout.iso(updates.filter_map(&:checked_at).first),
        runs: found.map do |place, update|
          { host: place.host, stack: place.stack, service: place.service, source: place.source, working_dir: place.working_dir,
            rebuilt: update.present? && update.rebuilt.present? }
        end
      }
    end

    def compare(image_tag, running)
      release = ImageTag::Version.parse(image_tag.newest_tag) unless image_tag.newest_tag == image_tag.tag
      major = ImageTag::Version.parse(image_tag.newest_major_tag)
      # With a newer release out, that this one was rebuilt is beside the point.
      rebuilt = image_tag.tag if release.nil? && running.any? { |container| container.digests.none? { |digest| digest.end_with?("@#{image_tag.digest}") } }

      if release || major || rebuilt then Update.new(release: release, major: major, rebuilt: rebuilt, checked_at: image_tag.checked_at)
      elsif image_tag.newest_tag.nil? && !image_tag.floating?
        Update.new(unknown: "Its tag doesn't say which of its releases are newer", checked_at: image_tag.checked_at)
      end
    end

    def no_key(container)
      container.digests.any? ? "It runs by its digest, with no tag to ask about" : "It was built on its host, so there's no registry to ask"
    end

    def unanswered(image_tag)
      image_tag&.check_error || "Not checked yet"
    end
end
