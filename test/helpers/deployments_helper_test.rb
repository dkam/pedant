require "test_helper"

class DeploymentsHelperTest < ActionView::TestCase
  CREATED = Time.utc(2026, 12, 11, 20, 43, 42)

  test "a service has run since its containers last started, not since they were created" do
    assert_equal "running for 22 hours", words("Up 22 hours (healthy)")
    assert_equal "running for about a minute", words("Up About a minute")
    assert_equal "Created 2026-12-11T20:43:42Z", span("Up 22 hours")["title"]
  end

  test "containers that started at different times each say so, and alike ones say it once" do
    assert_equal "running for 4 minutes", words("Up 4 minutes (healthy)", "Up 4 minutes")
    assert_equal "running for 4 minutes and 3 days", words("Up 4 minutes", "Up 3 days")
  end

  test "with no word from Docker on how long, it's running" do
    assert_equal "running", words(nil)
    assert_equal "running", words("running")
  end

  test "only a running service says how long, and a stopped one is in Docker's words" do
    assert_equal "image differs", words("Up 22 hours", status: :differs)
    assert_equal "stopped: Exited (1) 3 minutes ago", words("Exited (1) 3 minutes ago", status: :stopped, state: "exited")
  end

  private
    def words(...) = span(...).text

    def span(*docker, status: :running, state: "running")
      containers = docker.map do |said|
        Deployments::Running::Container.new(**Deployments::Running::Container.members.index_with(nil), state: state, status: said, created_at: CREATED)
      end
      service = Readout::Deployments::Service.new(name: "web", image: "example/app:1", resolved: true, containers: containers, status: status)
      Nokogiri::HTML5.fragment(service_status(service)).at("span")
    end
end
