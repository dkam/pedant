# A release's tag taken apart, so that it's compared only with tags written the
# same way: 6.44.1-alpine with 6.84.0-alpine, and never with 6-alpine, 6.84.0
# or v6.84.0.
class ImageTag::Version < Data.define(:tag, :prefix, :release, :suffix)
  # At least two numbers: 2-alpine is a name that moves, not a release. Six
  # digits at most in the first, which leaves out dates such as 20260127.
  FORMAT = /\A(?<prefix>v?)(?<release>\d{1,6}(?:\.\d{1,9})+)(?<suffix>-[a-z][\w.-]*)?\z/i
  # Not a variant of the image, such as -alpine, but a release that isn't out.
  PRERELEASE = /\A-(?:alpha|beta|rc|dev|pre|canary|nightly|next|snapshot|unstable)(?=[\d.-]|\z)/i

  # nil for a tag that isn't a release.
  def self.parse(tag)
    match = FORMAT.match(tag.to_s) or return
    new(tag: tag, prefix: match[:prefix], release: match[:release], suffix: match[:suffix]) unless match[:suffix]&.match?(PRERELEASE)
  end

  def numbers = release.split(".").map(&:to_i)
  def major = numbers.first
  def like?(other) = [ prefix, suffix, numbers.size ] == [ other.prefix, other.suffix, other.numbers.size ]

  # "v1.8.3", without what says which variant it is.
  def to_s = "#{prefix}#{release}"

  # [the newest tag in this major version, the newest in a later one or nil].
  # Nil if the repository has no other tag like this one: then nothing says
  # how its releases follow each other, such as a build number in the suffix.
  def newest_among(tags)
    versions = tags.filter_map { |tag| self.class.parse(tag) }.select { |version| like?(version) }
    return if versions.none? { |version| version.tag != tag }

    newest = [ self, *versions ].max_by(&:numbers)
    same_major = [ self, *versions.select { |version| version.major == major } ].max_by(&:numbers)
    [ same_major.tag, (newest.tag if newest.major > major) ]
  end
end
