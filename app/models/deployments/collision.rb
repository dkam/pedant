# What two stacks on one host both claim (ADR 0044, Deployments::Clashes): a
# stack name declared more than once, a container_name, a published port, or
# a volume or network both name and create.
#
# Each is alerted once when it appears and once when it's gone. While it's
# open it's a row here, so the check every minute doesn't alert it again. It's
# worked out from git, so a wiped table loses only history.
class Deployments::Collision < ApplicationRecord
  self.table_name = "deployment_collisions"

  KINDS = Deployments::Clashes::KINDS.keys.freeze

  has_many :alerts, foreign_key: :collision_id, inverse_of: :collision, dependent: :nullify

  validates :kind, inclusion: { in: KINDS }
  validates :host, :value, presence: true

  scope :unresolved, -> { where(resolved_at: nil) }

  # Opens a collision for each clash that isn't open yet, and resolves the
  # open ones that are gone. Nothing on a host is resolved while what its
  # deploy files declare isn't all known (Desired#settled_on?), since a clash
  # missing then is missing only from Pedant's reading.
  def self.check!(desired = Deployments::Desired.new, now: Time.current)
    still_open = unresolved.index_by(&:identity)
    found = Deployments::Clashes.new(desired).to_a.index_by(&:identity)

    found.each do |identity, clash|
      if (collision = still_open[identity])
        collision.update!(claimants: clash.claimants) if collision.claimants != clash.claimants
      else
        open!(clash, now)
      end
    end

    still_open.except(*found.keys).each_value { |collision| collision.resolve!(now) if desired.settled_on?(collision.host) }
  end

  # The alert, or nil if another check opened it first.
  def self.open!(clash, now)
    transaction do
      create!(**clash.to_h, opened_at: now).alerts.create!(kind: "collision", title: clash.title, message: clash.message)
    end
  rescue ActiveRecord::RecordNotUnique
    # Another check opened it first.
  end

  def identity = [ host, kind, value ]

  def clash = Deployments::Clashes::Clash.new(host: host, kind: kind, value: value, claimants: claimants)

  # Alerted only by the check that resolves it, if two overlap.
  def resolve!(now)
    transaction do
      if self.class.unresolved.where(id: id).update_all(resolved_at: now, updated_at: now) == 1
        alerts.create!(kind: "collision_resolved", title: clash.resolved_title, message: "It was for #{open_for(now - opened_at)}.")
      end
    end
  end

  private
    def open_for(seconds) = seconds < 30 ? "under a minute" : Uptime.to_the_minute(seconds)
end
