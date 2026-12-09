# The deployments page (dkam/pedant#16): what git says each host should run,
# from Deployments::Desired. The running side joins it once the hosts report
# (step 3), and a deployments tool over MCP reads the same thing (step 4).
class Readout::Deployments
  delegate :hosts, :reads, to: :@desired

  def initialize(desired: Deployments::Desired.new)
    @desired = desired
  end

  # The deploy files' problems, then what two stacks on a host both claim
  # (ADR 0044). A stack name declared twice is already among the problems.
  def problems
    @problems ||= @desired.problems + Deployments::Clashes.new(@desired).to_a.reject { |clash| clash.kind == "name" }.map(&:problem)
  end
end
