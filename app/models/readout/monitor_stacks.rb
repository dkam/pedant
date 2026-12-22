# The stack a monitor is in, and the version of each image it runs, for the
# monitor's page (ADR 0050). Which stack comes from the monitor's folder, as on
# the front page (Readout::Stacks). What runs, beside what git says, is the
# stacks page's (Readout::Deployments).
class Readout::MonitorStacks
  # uses are Readout::Deployments::Use, one for each image at each version.
  Stack = Data.define(:host, :name, :uses)

  def initialize(monitor)
    @monitor = monitor
  end

  # One for each host the folder is deployed to, so usually one. None for a
  # monitor in a folder doco-cd doesn't deploy.
  def stacks
    @stacks ||= Readout::Stacks.new.deployed_with(@monitor).sort_by(&:host).map do |declared|
      Stack.new(host: declared.host, name: declared.name, uses: by_image(deployments.uses_in(declared)))
    end
  end

  private
    def deployments = @deployments ||= Readout::Deployments.new

    # By the image's last name, as the stacks page lists them.
    def by_image(uses)
      uses.group_by { |use| [ use.reference, use.service.image, use.service.status ] }.values.map { |alike| together(alike) }
        .sort_by { |use| [ use.repository ? 0 : 1, File.basename(use.repository.to_s), use.reference.to_s ] }
    end

    # An app's web and worker run one image, so they're one line.
    def together(uses)
      services = uses.map(&:service)
      uses.first.with(service: services.first.with(name: services.map(&:name).join(", "), containers: services.flat_map(&:containers)))
    end
end
