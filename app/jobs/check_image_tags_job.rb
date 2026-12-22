# Asks the registries about the image tags that run (ADR 0051). It runs every
# ten minutes so that a version just deployed is looked up soon, and most runs
# have nothing due: each tag is asked about once a day.
class CheckImageTagsJob < ApplicationJob
  limits_concurrency to: 1, key: "image_tags", duration: 30.minutes, on_conflict: :discard

  def perform = ImageTag.refresh
end
