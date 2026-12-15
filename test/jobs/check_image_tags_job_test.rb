require "test_helper"

class CheckImageTagsJobTest < ActiveJob::TestCase
  test "it's scheduled wherever checks run, and with nothing running it asks nothing" do
    %w[ development production ].each do |environment|
      task = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/recurring.yml"))[environment]["check_image_tags"]
      assert_equal "CheckImageTagsJob", task["class"]
      assert_equal 10.minutes, Fugit.parse(task["schedule"]).rough_frequency
    end

    CheckImageTagsJob.perform_now

    assert_empty ImageTag.all
  end
end
