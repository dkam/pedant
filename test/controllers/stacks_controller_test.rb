require "test_helper"

class StacksControllerTest < ActionDispatch::IntegrationTest
  REDIS = "redis:7.4.10-alpine@sha256:e7723ff73d963f5cc6d9c4643ea3d989527a402a319239054e9472a7fb9219a2"

  setup { create_password_owner }

  test "the stacks page needs a login" do
    get stacks_url

    assert_redirected_to login_url
  end

  test "each host lists the stacks git declares for it, with their images and the commit each source was read at" do
    sign_in_with_password
    source = git_source(
      ".doco-cd.misc01.yml" => "name: redis-booko\nworking_dir: misc01/redis-booko\n---\nname: app\nworking_dir: app\n",
      "misc01/redis-booko/compose.yaml" => compose_file(redis: REDIS),
      "app/compose.yaml" => compose_file(web: "ghcr.io/dkam/app:${TAG}")
    )
    File.write(File.join(source.path, "notes.txt"), "an edit on the host")
    source.sync!

    get stacks_url

    assert_response :success
    assert_select "header a[href=?]", stacks_path
    assert_select "[data-sources] h2 a[href=?]", settings_path(anchor: "sources")
    assert_select "[data-sources] [data-source-name=booko-services] code", source.commit_sha.first(7)
    assert_select "[data-source-name=booko-services]", /local changes, which aren't read/
    assert_select "[data-host=misc01] [data-stack=redis-booko]", /misc01\/redis-booko/
    assert_select "[data-host=misc01] [data-stack=redis-booko] [data-service=redis] code[title=?]", REDIS, text: "redis:7.4.10-alpine@sha256:e7723ff73d96…"
    assert_select "[data-host=misc01] [data-stack=app] [data-service=web]", /ghcr.io\/dkam\/app:\$\{TAG\}\s+as written/
  end

  test "problems in the deploy files are shown, and the rest still is" do
    sign_in_with_password
    git_source(
      ".doco-cd.misc01.yml" => "working_dir: forgot-the-name\n---\nname: redis-booko\nworking_dir: redis\n",
      "redis/compose.yaml" => compose_file(redis: REDIS)
    )

    get stacks_url

    assert_select ".alert li", "booko-services: .doco-cd.misc01.yml: stack 1 has no name"
    assert_select "[data-stack=redis-booko]"
  end

  test "with no deploy files, the page says where they come from" do
    sign_in_with_password
    monitor_source({}, "koti-stacks").sync!

    get stacks_url

    assert_select "[data-source-name=koti-stacks]", /Not a git checkout/
    assert_select "main", /No source declares a stack yet/
  end

  test "what runs is beside what git says, and where they differ Pedant is pedantic" do
    sign_in_with_password
    git_source(
      ".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n",
      "app/compose.yaml" => compose_file(web: "ghcr.io/dkam/app:v1.12.3", redis: REDIS, worker: "ghcr.io/dkam/app:v1.12.3")
    )
    host_reports "misc01", [
      container("app", "web", "ghcr.io/dkam/app:v1.12.2"), container("app", "redis", REDIS),
      container("app", "worker", "ghcr.io/dkam/app:v1.12.3", state: "exited", status: "Exited (1) 3 minutes ago"),
      container("matomo", "web", "matomo:5.3.2-apache")
    ]

    get stacks_url

    assert_select "[data-host=misc01] [data-stack=app]" do
      assert_select "code[title=?]", "5bd73e6aaaa", text: "5bd73e6"
      assert_select "[data-service=web][data-status=differs] p", "Well, actually, misc01 is running app v1.12.2, and git says app v1.12.3."
      assert_select "[data-service=redis][data-status=running]", /running for 2 days/
      assert_select "[data-service=worker][data-status=stopped]", /stopped: Exited \(1\) 3 minutes ago/
    end
    assert_select "[data-host=misc01]", /reported less than a minute ago/
    assert_select "[data-host=misc01] [data-undeclared]", /1 container that no deploy file declares/
    assert_select "[data-undeclared] [data-project=matomo] [data-container=matomo-web-1]", /matomo:5.3.2-apache/
  end

  test "another build of the same tag differs, and the page says it's the build" do
    sign_in_with_password
    git_source(".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n", "app/compose.yaml" => compose_file(redis: REDIS))
    host_reports "misc01", [ container("app", "redis", "redis:7.4.10-alpine", digests: [ "redis@sha256:0000" ]) ]

    get stacks_url

    assert_select "[data-service=redis][data-status=differs] p", "Well, actually, misc01 is running a different build of redis 7.4.10-alpine from the one git says."
  end

  test "a host that has gone quiet is unknown, and says since when" do
    sign_in_with_password
    git_source(".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n", "app/compose.yaml" => compose_file(web: "app:v2"))
    host_reports "misc01", [ container("app", "web", "app:v1"), container("matomo", "web", "matomo") ], at: 3.hours.ago

    get stacks_url

    assert_select "[data-host=misc01] [data-unknown]", /unknown: it last reported about 3 hours ago/
    assert_select "[data-service=web][data-status=unknown]"
    assert_select "[data-undeclared]", count: 0
    assert_select "main", text: /Well, actually/, count: 0
  end

  test "a host that reports and has no deploy file shows what it runs" do
    sign_in_with_password
    host_reports "grab01", [ container(nil, nil, "sha256:aaaa", name: "adhoc", digests: [ "ghcr.io/dkam/adhoc@sha256:bbbb" ], deployment: nil) ]

    get stacks_url

    assert_select "[data-host=grab01]", /No source has a deploy file for it/
    assert_select "[data-host=grab01] [data-container=adhoc] code", "ghcr.io/dkam/adhoc@sha256:bbbb…"
    assert_select "main", text: /No source declares a stack yet/, count: 0
  end

  # Grouping (ADR 0048)

  def a_host_with_an_undeclared_stack
    git_source(
      ".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n",
      "app/compose.yaml" => compose_file(web: "ghcr.io/dkam/app:v2", redis: REDIS)
    )
    host_reports "misc01", [
      container("app", "web", "ghcr.io/dkam/app:v1"), container("app", "redis", REDIS),
      container("cache", "redis", "redis:8", version: "8.4.1")
    ]
  end

  test "by host unless asked otherwise, and the page says which" do
    sign_in_with_password
    a_host_with_an_undeclared_stack

    [ stacks_url, stacks_url(by: "host"), stacks_url(by: "colour"), "#{stacks_url}?by[]=source" ].each do |url|
      get url

      assert_response :success
      assert_select "nav [aria-current=page]", "Host"
      assert_select "section[data-host=misc01] [data-stack=app]", /booko-services: app\//
    end
    assert_select "nav a[href=?]", stacks_path, "Host"
    assert_select "nav a[href=?]", stacks_path(by: "source"), "Source"
    assert_select "nav a[href=?]", stacks_path(by: "image"), "Image"
  end

  test "by source, each repo lists its stacks and the host each is on" do
    sign_in_with_password
    a_host_with_an_undeclared_stack

    get stacks_url(by: "source")

    assert_select "nav [aria-current=page]", "Source"
    assert_select "section[data-source-name=booko-services]" do
      assert_select "code", Source.find_by!(name: "booko-services").commit_sha.first(7)
      assert_select "[data-stack=app]", /on misc01/
      assert_select "[data-stack=app] [data-service=web] p", "Well, actually, misc01 is running app v1, and git says app v2."
    end
    assert_select "section[data-source-name=reporters]", /It has no stacks/
    assert_select "section[data-no-source] summary", /misc01: 1 container that no deploy file declares/
    assert_select "li[data-source-name]", count: 0
  end

  test "by source, a repo's stacks that doco-cd doesn't deploy are listed too" do
    sign_in_with_password
    a_host_with_an_undeclared_stack
    git_source({ "iroh-relay/compose.yaml" => compose_file(relay: "n0computer/iroh-relay:v1.5.0") }, "silodrive-infra")

    get stacks_url(by: "source")

    assert_select "section[data-source-name=silodrive-infra]" do
      assert_select "details[data-undeployed][open] summary", "1 stack that doco-cd doesn't deploy"
      assert_select "details[data-undeployed] li", "iroh-relay/"
    end
    assert_select "section[data-source-name=booko-services] [data-undeployed]", count: 0
  end

  test "by image, each lists what uses it, at which version" do
    sign_in_with_password
    a_host_with_an_undeclared_stack

    get stacks_url(by: "image")

    assert_select "nav [aria-current=page]", "Image"
    assert_select "[data-image='docker.io/library/redis']" do
      assert_select "td", /2 versions/
      assert_select "[data-version='7.4.10-alpine'] [data-use='misc01 app redis']", /running for 2 days/
      assert_select "[data-version='8'] [data-use='misc01 cache redis']", /labelled 8.4.1\s+Up 2 days/
    end
    assert_select "[data-image='ghcr.io/dkam/app'] [data-version=v1] [data-use='misc01 app web'] p", "Well, actually, misc01 is running app v1, and git says app v2."
  end

  test "by image with nothing reporting, what git says is shown as that" do
    sign_in_with_password
    git_source(".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n", "app/compose.yaml" => compose_file(web: "ghcr.io/dkam/app:v2"))

    get stacks_url(by: "image")

    assert_select "[data-image='ghcr.io/dkam/app'] [data-version=v2] [data-use='misc01 app web']", /in git/
  end

  test "each grouping says where stacks come from when there are none" do
    sign_in_with_password

    StacksController::GROUPINGS.each do |grouping|
      get stacks_url(by: grouping)

      assert_response :success
      assert_select "main", /No source declares a stack yet/
    end
  end

  test "the page's old address still finds it" do
    sign_in_with_password

    get "/deployments"

    assert_redirected_to stacks_url
  end
end
