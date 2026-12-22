# An image reference taken apart, so two ways of writing one image compare as
# the same: redis, redis:latest and docker.io/library/redis:latest.
class Deployments::Image < Data.define(:repository, :tag, :digest)
  REFERENCE = /\A(?<repository>.+?)(?::(?<tag>[^:\/]+))?\z/

  # nil for what isn't a reference. Docker gives a container's image as an id
  # (sha256:…) once the tag it was started from names another image.
  def self.parse(reference)
    return if reference.blank? || reference.start_with?("sha256:")

    name, digest = reference.split("@", 2)
    match = REFERENCE.match(name.to_s) or return
    new(repository: full_name(match[:repository]), tag: match[:tag] || ("latest" unless digest), digest: digest)
  end

  # With its registry, as Docker fills it in.
  def self.full_name(repository)
    registry, path = repository.split("/", 2)
    if path.nil? then "docker.io/library/#{repository}"
    elsif registry == "index.docker.io" then full_name("docker.io/#{path}")
    elsif registry == "docker.io" then path.include?("/") ? repository : "docker.io/library/#{path}"
    elsif registry.match?(/[.:]/) || registry == "localhost" then repository
    else "docker.io/#{repository}"
    end
  end
  private_class_method :full_name
end
