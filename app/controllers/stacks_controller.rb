# What runs where (dkam/pedant#16): the stacks in every source's
# .doco-cd.<host>.yml files, beside what each host reports it runs
# (Readout::Deployments), grouped by host, source or image (ADR 0048).
class StacksController < ApplicationController
  GROUPINGS = %w[ host source image ].freeze

  def index
    @grouping = GROUPINGS.find { |grouping| grouping == params[:by] } || GROUPINGS.first
    @readout = Readout::Deployments.new
  end
end
