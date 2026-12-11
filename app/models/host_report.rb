# What one host last said it runs (ADR 0046): the JSON its fleet reporter
# (reporter/) pushes every minute to the push monitor whose reports: names the
# host. Only the latest is kept.
#
# The reporter selects these fields on the host, so nothing else leaves it
# (ADR 0007). They're selected again here: a reporter that sends more, such as
# an environment or a command line, has it dropped before it's stored.
#
# Read it through Deployments::Running, which doesn't say where the list came
# from.
class HostReport < ApplicationRecord
  # A push that should carry a report, and doesn't carry one Pedant can read.
  class Invalid < StandardError; end

  TEXT_FIELDS = %w[ name project service image image_id state status version revision
    deployment deployed_sha deployed_from ].freeze
  MAX_CONTAINERS = 1000
  MAX_DIGESTS = 20
  MAX_TEXT = 500

  belongs_to :monitor, class_name: "Uptime::Monitor"

  class << self
    # Replaces what the monitor's host last reported. report is the push's
    # report parameter, whatever the sender made it.
    def receive!(monitor, report)
      fields = fields_from(report)
      find_or_initialize_by(monitor: monitor).tap { |record| record.update!(**fields, reported_at: Time.current) }
    end

    private
      def fields_from(report)
        report = report.to_unsafe_h if report.is_a?(ActionController::Parameters)
        raise Invalid, "The push carried no report" unless report.is_a?(Hash)

        containers = report["containers"]
        raise Invalid, "The report has no list of containers" unless containers.is_a?(Array) && containers.all?(Hash)
        raise Invalid, "The report lists more than #{MAX_CONTAINERS} containers" if containers.size > MAX_CONTAINERS

        { architecture: text(report["architecture"]), containers: containers.map { |container| container_from(container) } }
      end

      def container_from(container)
        raise Invalid, "The report has a container with no name" if text(container["name"]).nil?

        fields = TEXT_FIELDS.to_h { |field| [ field, text(container[field]) ] }
        fields["created_at"] = (container["created_at"] if container["created_at"].is_a?(Integer))
        fields["digests"] = Array.wrap(container["digests"]).first(MAX_DIGESTS).filter_map { |digest| text(digest) }
        fields.compact
      end

      def text(value) = (value.strip.truncate(MAX_TEXT).presence if value.is_a?(String))
  end

  def host = monitor.reports

  # Whether the host has reported when it should have. Past that, what it ran
  # then says nothing about now.
  def current?(now = Time.current) = now <= monitor.next_push_due_from(reported_at)

  # "12 containers, 11 running": the push's message.
  def summary
    running = containers.count { |container| container["state"] == "running" }
    "#{containers.size} #{"container".pluralize(containers.size)}, #{running} running"
  end
end
