# What's newer than what runs (ADR 0051), from what each registry last said
# (ImageTag). It's worked out here, against the hosts' reports, so a deploy
# shows without waiting for the next check.
class Readout::Updates
  # release and major are ImageTag::Version: the newest in the major version
  # that runs, and in a later one. rebuilt is the tag, when it now points to
  # another image than the one that runs. unknown is why Pedant can't say, and
  # is never left out: "can't tell" mustn't read as "current".
  Update = Data.define(:release, :major, :rebuilt, :unknown) do
    def initialize(release: nil, major: nil, rebuilt: nil, unknown: nil) = super
  end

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
    return Update.new(unknown: unanswered(image_tag)) unless image_tag&.answered?(@now)

    compare(image_tag, running)
  end

  private
    def image_tags = @image_tags ||= ImageTag.all.index_by(&:key)

    def compare(image_tag, running)
      release = ImageTag::Version.parse(image_tag.newest_tag) unless image_tag.newest_tag == image_tag.tag
      major = ImageTag::Version.parse(image_tag.newest_major_tag)
      # With a newer release out, that this one was rebuilt is beside the point.
      rebuilt = image_tag.tag if release.nil? && running.any? { |container| container.digests.none? { |digest| digest.end_with?("@#{image_tag.digest}") } }

      if release || major || rebuilt then Update.new(release: release, major: major, rebuilt: rebuilt)
      elsif image_tag.newest_tag.nil? && !image_tag.floating?
        Update.new(unknown: "Its tag doesn't say which of its releases are newer")
      end
    end

    def no_key(container)
      container.digests.any? ? "It runs by its digest, with no tag to ask about" : "It was built on its host, so there's no registry to ask"
    end

    def unanswered(image_tag)
      image_tag&.check_error || "Not checked yet"
    end
end
