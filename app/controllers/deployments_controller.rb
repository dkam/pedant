# What runs where (dkam/pedant#16): each host's stacks from its
# .doco-cd.<host>.yml in every source, beside what the host reports it runs
# (Readout::Deployments).
class DeploymentsController < ApplicationController
  def index
    @readout = Readout::Deployments.new
  end
end
