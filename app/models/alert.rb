# Something Pedant told someone (ADR 0013): a monitor went down, is still
# down, or recovered; two stacks on a host claim the same thing, or no longer
# do (ADR 0044); or a test from the alerts page. Once committed, it's
# queued for every enabled channel. A test is sent straight away instead,
# through the one channel being tested.
class Alert < ApplicationRecord
  KINDS = %w[ down reminder recovered collision collision_resolved test ].freeze

  belongs_to :monitor, class_name: "Uptime::Monitor", optional: true
  belongs_to :collision, class_name: "Deployments::Collision", optional: true
  has_many :deliveries, class_name: "AlertDelivery", dependent: :delete_all

  validates :kind, inclusion: { in: KINDS }

  after_create_commit :deliver_later, unless: -> { kind == "test" }

  def deliver_later
    AlertChannel.enabled.find_each { |channel| DeliverAlertJob.perform_later(self, channel) }
  end

  # Where it points, in Pedant: its monitor's page, or for a collision the
  # deployments page. Nil for a test.
  def path
    if monitor_id
      Rails.application.routes.url_helpers.monitor_path(monitor_id)
    elsif collision_id
      Rails.application.routes.url_helpers.deployments_path
    end
  end
end
