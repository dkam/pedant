# A stack's line on the front page (Readout::Stacks).
module StacksHelper
  DOTS = {
    "down" => "bg-bad-line", "warn" => "bg-warn-line", "up" => "bg-good-line",
    "unknown" => "bg-faint", "pending" => "bg-well-strong", "hidden" => "bg-well-strong"
  }.freeze

  # The colour of a stack's worst monitor, or a hollow ring for a stack with none.
  def stack_dot(state) = DOTS.fetch(state, "border border-rule-strong")

  # "1 warn · 14 up", worst first.
  def states_in_words(states) = states.map { |state, count| "#{count} #{state}" }.join(" · ")

  # Its whole folder, so a/b and a-b differ. An id can hold anything but spaces.
  def stack_id(stack) = "stack-#{stack.source.id}-#{stack.folder.tr(" ", "-")}"

  # "hetz01 spool", or just the name of one that isn't on one host.
  def stack_in_words(stack) = [ stack.host, stack.name ].compact.join(" ")

  # "ghcr.io/dkam/splat:v1.30.6@sha256:…" as "splat v1.30.6".
  def image_in_short(image)
    File.basename(image.split("@").first).sub(":", " ")
  end
end
