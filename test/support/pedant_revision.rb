# Pedant's own revision, which a test doesn't have (config/initializers/
# revision.rb says "unknown" with no VERSION file), and a host reporting the
# container that runs it, for finding itself among what the hosts report
# (ADR 0054).
module PedantRevision
  REVISION = "285f17e3544f0d71077106441fcf587f515fc2a4"

  def with_revision(revision = REVISION)
    previous = Rails.application.config.x.revision
    Rails.application.config.x.revision = revision
    yield
  ensure
    Rails.application.config.x.revision = previous
  end

  # grab01 runs Pedant as this image, pulled as digest.
  def pedant_runs(image, digest, host: "grab01", revision: REVISION, at: 10.seconds.ago)
    repository = image.split(":").first
    host_reports host, [ container("pedant", "pedant", image, name: "pedant", revision: revision, digests: [ "#{repository}@#{digest}" ], deployment: nil) ], at: at
  end

  # What the registry last said about Pedant's image.
  def pedant_answered(tag, digest:, newest_tag: tag, newest_major_tag: nil, repository: "ghcr.io/dkam/pedant")
    ImageTag.create!(repository: repository, tag: tag, digest: digest, newest_tag: newest_tag, newest_major_tag: newest_major_tag,
      checked_at: Time.current, attempted_at: Time.current)
  end
end

ActiveSupport::TestCase.include PedantRevision
