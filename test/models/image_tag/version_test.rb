require "test_helper"

# Which of a repository's tags are newer releases of one like it (ADR 0051).
class ImageTag::VersionTest < ActiveSupport::TestCase
  def newest(tag, among) = ImageTag::Version.parse(tag).newest_among(among)

  test "the newest in the same major version, and the newest in a later one" do
    tags = %w[ 5 5-apache 5.3.2-apache 5.14.3-apache 5.15.0-fpm 5.16.0 5.9.1-apache 6.0.0-apache 6.1.0-fpm latest ]

    assert_equal [ "5.14.3-apache", "6.0.0-apache" ], newest("5.3.2-apache", tags)
    assert_equal [ "6.0.0-apache", nil ], newest("6.0.0-apache", tags)
  end

  test "numbers are compared as numbers, and only tags written the same way" do
    assert_equal [ "0.141.0", nil ], newest("0.136.0", %w[ 0.136.0 0.9.0 0.141.0 0.142 v0.150.0 0.142.0-alpine ])
    assert_equal [ "v1.8.3", nil ], newest("v1.8.1", %w[ v1.8.1 v1.8.3 v1.8.3-slim v1.9.0-rc1 1.9.9 v1.8 ])
    assert_equal [ "24.10", "26.04" ], newest("24.04", %w[ 24.04 24.10 26.04 22.04 ])
  end

  test "the newest release is newest among the rest, whether or not the registry lists it" do
    assert_equal [ "1.14.0", nil ], newest("1.14.0", %w[ 1.13.0 1.14.0 ])
    assert_equal [ "1.14.0", nil ], newest("1.14.0", %w[ 1.13.0 ])
  end

  test "with no other tag like it, nothing says what's newer" do
    assert_nil newest("1.2.3-ls45", %w[ 1.2.3-ls45 1.2.4-ls46 latest ])
    assert_nil newest("3.1.0", %w[ 3.1.0 latest ])
  end

  test "a name that moves, a commit, a date or a pre-release isn't a release" do
    %w[ latest 17 2-alpine buildx-stable-1 771c54157fb6fed9be55d4d61fa8f65e703c1c5d 20260127 20260127.1 0.17.0-dev.1 2.0.0-rc1 2.0.0-beta 1.2.3-4 ].each do |tag|
      assert_nil ImageTag::Version.parse(tag), tag
    end
    assert_nil ImageTag::Version.parse(nil)
    assert_equal "-devian", ImageTag::Version.parse("1.2.3-devian").suffix, "a word that only starts like a pre-release"
  end

  test "it reads as the release, without its variant" do
    assert_equal "v6.84.0", ImageTag::Version.parse("v6.84.0-alpine3.22").to_s
  end
end
