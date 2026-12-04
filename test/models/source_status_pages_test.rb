require "test_helper"

# Status pages are defined in monitors.yml beside the monitors they roll up
# (ADR 0040), and synced as monitors are: a copy of the file, rewritten at
# every sync.
class SourceStatusPagesTest < ActiveSupport::TestCase
  MONITORS = {
    "booko-au" => { "http" => "https://booko.com.au/up" },
    "booko-redis" => { "http" => "https://booko.com.au/up/redis" },
    "newsletter" => { "http" => "https://newsletter.booko.info/" }
  }.freeze

  BOOKO = {
    "title" => "Booko",
    "host" => "status.booko.info",
    "lines" => { "Booko" => %w[ booko-au booko-redis ], "Newsletter" => [ "newsletter" ] }
  }.freeze

  test "a status page is read with its lines in order, each naming the monitors it rolls up" do
    source = page_source("booko" => BOOKO)

    source.sync!

    page = source.status_pages.sole
    assert_equal [ "booko", "Booko", "status.booko.info", "monitors.yml" ], [ page.key, page.title, page.host, page.defined_in ]
    assert_equal [ { "name" => "Booko", "monitors" => %w[ booko-au booko-redis ] }, { "name" => "Newsletter", "monitors" => [ "newsletter" ] } ], page.lines
    assert_empty source.sync_error_list
  end

  test "a page needs only lines: its title is its key's, and it has no host of its own" do
    source = page_source("silo-drive" => { "lines" => { "Relay" => "newsletter" } })

    source.sync!

    page = source.status_pages.sole
    assert_equal [ "Silo Drive", nil ], [ page.title, page.host ]
    assert_equal [ { "name" => "Relay", "monitors" => [ "newsletter" ] } ], page.lines
  end

  test "a page can be in a stack's file, and in a file with no monitors" do
    source = monitor_source(
      "monitors.yml" => { "booko-au" => { "http" => "https://booko.com.au/up" } },
      "status/monitors.yml" => { "status_pages" => { "booko" => { "lines" => { "Booko" => [ "booko-au" ] } } } }.to_yaml
    )

    source.sync!

    assert_equal "status/monitors.yml", source.status_pages.sole.defined_in
    assert_empty source.sync_error_list
  end

  test "a line that names something that isn't a monitor in this repo is an error, and the page isn't made" do
    source = page_source("booko" => BOOKO.merge("lines" => { "Booko" => %w[ booko-au booko-db ] }))

    source.sync!

    assert_empty source.status_pages
    assert_includes source.sync_error_list, "monitors.yml: status page booko: line Booko names booko-db, which isn't a monitor in this repo"
  end

  test "a monitor in another repo can't be on this repo's page" do
    monitor_source({ "monitors.yml" => { "relay" => { "http" => "https://relay.silodrive.io/ping" } } }, "silo").sync!
    source = page_source("booko" => { "lines" => { "Relay" => [ "relay" ] } })

    source.sync!

    assert_empty source.status_pages
    assert_includes source.sync_error_list, "monitors.yml: status page booko: line Relay names relay, which isn't a monitor in this repo"
  end

  test "a page that becomes invalid keeps its last good definition" do
    source = page_source("booko" => BOOKO)
    source.sync!

    write_page_files(source, "booko" => BOOKO.merge("title" => "Booko!", "lines" => { "Booko" => [ "booko-db" ] }))
    source.sync!

    page = source.status_pages.sole
    assert_equal [ "Booko", %w[ booko-au booko-redis ] ], [ page.title, page.lines.first["monitors"] ]
    assert_equal 1, source.sync_error_list.grep(/status page booko/).size
  end

  test "what a page is checked for" do
    {
      { "Booko" => { "lines" => { "Booko" => [ "booko-au" ] } } } => "status page Booko: not a valid key (lowercase letters, digits, - and _)",
      { "booko" => [ "booko-au" ] } => "status page booko: should be a map of title, host and lines",
      { "booko" => { "lines" => { "Booko" => [ "booko-au" ] }, "public" => true } } => "status page booko: unknown field public",
      { "booko" => { "title" => "", "lines" => { "Booko" => [ "booko-au" ] } } } => "status page booko: title must be text",
      { "booko" => { "host" => "https://status.booko.info/", "lines" => { "Booko" => [ "booko-au" ] } } } => "status page booko: host must be a host name, such as status.example.com",
      { "booko" => { "title" => "Booko" } } => "status page booko: needs lines: each line's name, and the monitors it rolls up",
      { "booko" => { "lines" => { "Booko" => [] } } } => "status page booko: line Booko should list monitor keys, such as [booko-au]",
      { "booko" => { "lines" => { "Booko" => { "booko-au" => true } } } } => "status page booko: line Booko should list monitor keys, such as [booko-au]"
    }.each do |pages, error|
      source = page_source(pages)
      source.sync!

      assert_empty source.status_pages, error
      assert_includes source.sync_error_list, "monitors.yml: #{error}"
    end
  end

  test "a page's key and its host are its alone, across every repo" do
    silo_pages = {
      "booko" => { "lines" => { "Relay" => [ "relay" ] } },
      "silo" => { "host" => "status.booko.info", "lines" => { "Relay" => [ "relay" ] } }
    }
    page_source(silo_pages, { "relay" => { "http" => "https://relay.silodrive.io/ping" } }, "silo").sync!
    source = page_source("booko" => BOOKO, "other" => BOOKO.merge("title" => "Other", "lines" => { "Other" => [ "newsletter" ] }))

    source.sync!

    assert_empty source.status_pages
    assert_includes source.sync_error_list, "monitors.yml: status page booko: is already a status page in silo"
    assert_includes source.sync_error_list, "monitors.yml: status page other: host status.booko.info is already silo's page"
  end

  test "a host can move from one of a repo's pages to another in one commit, whichever is first in the file" do
    source = page_source("booko" => BOOKO.merge("host" => "old.booko.info"), "next" => { "lines" => { "Booko" => [ "booko-au" ] } })
    source.sync!

    write_page_files(source, { "next" => { "host" => "old.booko.info", "lines" => { "Booko" => [ "booko-au" ] } }, "booko" => BOOKO })
    source.sync!

    assert_equal({ "booko" => "status.booko.info", "next" => "old.booko.info" }, source.status_pages.order(:key).pluck(:key, :host).to_h)
    assert_empty source.sync_error_list
  end

  test "a host an invalid page still holds isn't taken from it, and the rest of the sync carries on" do
    source = page_source("booko" => BOOKO)
    source.sync!

    write_page_files(source, { "next" => { "host" => "status.booko.info", "lines" => { "Booko" => [ "booko-au" ] } },
                               "booko" => BOOKO.merge("lines" => { "Booko" => [ "booko-db" ] }) },
      MONITORS.merge("tbdb" => { "http" => "https://thebookdb.info" }))
    source.sync!

    assert_equal({ "booko" => "status.booko.info" }, source.status_pages.pluck(:key, :host).to_h)
    assert_includes source.sync_error_list, "monitors.yml: status page next: host status.booko.info is already page booko's"
    assert source.monitors.exists?(key: "tbdb")
  end

  test "a host whose page can't let it go after all stays with that page, and the rest of the sync carries on" do
    page_source({ "silo" => { "host" => "status.silodrive.io", "lines" => { "Relay" => [ "relay" ] } } },
      { "relay" => { "http" => "https://relay.silodrive.io/ping" } }, "silo").sync!
    source = page_source("booko" => BOOKO)
    source.sync!

    # booko would move to silo's host, which it can't have, so it keeps its own.
    write_page_files(source, { "booko" => BOOKO.merge("host" => "status.silodrive.io"),
                               "next" => { "host" => "status.booko.info", "lines" => { "Booko" => [ "booko-au" ] } } },
      MONITORS.merge("tbdb" => { "http" => "https://thebookdb.info" }))
    source.sync!

    assert_equal({ "booko" => "status.booko.info" }, source.status_pages.pluck(:key, :host).to_h)
    assert_includes source.sync_error_list, "monitors.yml: status page booko: host status.silodrive.io is already silo's page"
    assert_includes source.sync_error_list, "monitors.yml: status page next: host status.booko.info is already another page's"
    assert source.monitors.exists?(key: "tbdb")
  end

  test "a page in a deeper file with a key the root file has is reported, and the root's is kept" do
    source = monitor_source(
      "monitors.yml" => { "monitors" => MONITORS, "status_pages" => { "booko" => BOOKO } }.to_yaml,
      "status/monitors.yml" => { "status_pages" => { "booko" => { "lines" => { "Other" => [ "newsletter" ] } } } }.to_yaml
    )

    source.sync!

    assert_equal "monitors.yml", source.status_pages.sole.defined_in
    assert_includes source.sync_error_list, "status/monitors.yml: status page booko is already defined in monitors.yml"
  end

  test "a page taken out of the file goes: it's a copy of the file, and nothing observed is lost" do
    source = page_source("booko" => BOOKO)
    source.sync!

    write_page_files(source, {})
    source.sync!

    assert_empty source.status_pages
    assert_equal 3, source.monitors.active.count
  end

  test "a file that doesn't parse keeps its pages" do
    source = page_source("booko" => BOOKO)
    source.sync!

    File.write(File.join(source.path, "monitors.yml"), "monitors: [unclosed")
    source.sync!

    assert_equal [ "booko" ], source.status_pages.pluck(:key)
  end

  test "an unknown top-level key is an error, the monitors are still read, and the file's pages are kept" do
    source = page_source("booko" => BOOKO)
    source.sync!

    File.write(File.join(source.path, "monitors.yml"), { "monitors" => MONITORS.merge("tbdb" => { "http" => "https://thebookdb.info" }), "status_page" => { "booko" => BOOKO } }.to_yaml)
    source.sync!

    assert_includes source.sync_error_list, "monitors.yml: unknown top-level key status_page; a monitors.yml has monitors: and status_pages:"
    assert source.monitors.exists?(key: "tbdb")
    assert_equal [ "booko" ], source.status_pages.pluck(:key)
  end

  private
    def page_source(pages, monitors = MONITORS, name = "booko")
      monitor_source({ "monitors.yml" => { "monitors" => monitors, "status_pages" => pages }.to_yaml }, name)
    end

    def write_page_files(source, pages, monitors = MONITORS)
      write_monitor_files(source.path, "monitors.yml" => { "monitors" => monitors, "status_pages" => pages }.to_yaml)
    end
end
