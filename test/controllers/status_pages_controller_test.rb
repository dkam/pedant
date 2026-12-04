require "test_helper"

# Public status pages (ADR 0040): at /status/<key> on Pedant, and at / on a
# page's own host, which shows nothing else of Pedant.
class StatusPagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @source = monitor_source({ "monitors.yml" => {
      "monitors" => {
        "booko-au" => { "name" => "Booko Australia", "http" => "https://booko.com.au/up/db" },
        "newsletter" => { "http" => "https://newsletter.booko.info/" }
      },
      "status_pages" => {
        "booko" => { "title" => "Booko", "host" => "status.booko.info",
                     "lines" => { "Booko" => [ "booko-au" ], "Newsletter" => [ "newsletter" ] } }
      }
    }.to_yaml }, "booko")
    @source.sync!
    @source.monitors.find_by!(key: "booko-au").update!(state: "down", state_changed_at: 10.minutes.ago,
      last_message: "Failed to open TCP connection to pg01:6432", last_latency_ms: 812)
    @source.monitors.find_by!(key: "newsletter").update!(state: "up", state_changed_at: 3.days.ago)
  end

  test "a status page needs no sign-in, and shows its lines and headline" do
    get "/status/booko"

    assert_response :success
    assert_select "h1", "Booko status"
    assert_select "[data-headline]", "Booko is down"
    assert_select "[data-line]", 2
    assert_select "[data-line='Booko'] [data-state='down']"
    assert_select "[data-line='Newsletter'] [data-state='up']"
  end

  test "it says nothing about the monitors behind a line" do
    get "/status/booko"

    [ "booko-au", "Booko Australia", "booko.com.au", "pg01", "812 ms", "Sign out", "Pedant" ].each do |secret|
      assert_not_includes response.body, secret
    end
  end

  test "it may be cached briefly by anyone, and sets no cookie" do
    get "/status/booko"

    assert_equal "max-age=30, public", response.headers["Cache-Control"]
    assert_nil response.headers["Set-Cookie"]
  end

  test "a page that isn't defined is not found" do
    get "/status/nope"

    assert_response :not_found
  end

  test "a page's own host shows the page at /" do
    host! "status.booko.info"
    get "/"

    assert_response :success
    assert_select "h1", "Booko status"
  end

  test "a page's own host shows nothing else of Pedant" do
    host! "status.booko.info"
    token, = push_token

    [ [ :get, "/login" ], [ :get, "/status/booko" ], [ :get, "/settings" ], [ :post, "/mcp" ], [ :get, "/api/push/#{token}" ], [ :get, "/up" ] ].each do |verb, path|
      send(verb, path)
      assert_response :not_found, "#{verb.upcase} #{path}"
    end
  end

  # Rails mounts Action Cable ahead of every route, so it would answer on the
  # status host too unless routes.rb mounts it after the status host's routes.
  # Its own 404 for a request that isn't a websocket says "Page not found";
  # the status host's is empty.
  test "a page's own host has no websocket endpoint, while Pedant's host keeps its own" do
    host! "status.booko.info"
    get "/cable"
    assert_response :not_found
    assert_empty response.body

    host! "www.example.com"
    get "/cable"
    assert_equal "Page not found", response.body
  end

  test "Pedant's own host is as it was" do
    get "/"

    assert_redirected_to login_url
  end

  test "the dashboard links each status page" do
    create_password_owner
    sign_in_with_password

    get "/"

    assert_select "a[href='/status/booko']", "Booko"
  end
end
