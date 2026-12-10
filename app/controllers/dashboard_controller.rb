# The front page: what needs attention, then every stack with its monitors
# (Readout::Stacks).
class DashboardController < ApplicationController
  def show
    @readout = Readout::Stacks.new
    @sources = Source.all
    @status_pages = StatusPage.order(:title, :key)
  end
end
