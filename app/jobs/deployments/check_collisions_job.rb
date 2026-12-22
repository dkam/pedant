# Alerts what two stacks on a host both claim, and its fix (ADR 0044). Every
# minute, reading each source at the commit it last synced.
class Deployments::CheckCollisionsJob < ApplicationJob
  def perform
    Deployments::Collision.check!
  end
end
