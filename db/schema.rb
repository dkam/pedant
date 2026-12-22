# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_19_210000) do
  create_table "alert_channels", force: :cascade do |t|
    t.string "type", null: false
    t.boolean "enabled", default: true, null: false
    t.json "settings", default: {}, null: false
    t.text "secret"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["type"], name: "index_alert_channels_on_type", unique: true
  end

  create_table "alert_deliveries", force: :cascade do |t|
    t.integer "alert_id", null: false
    t.integer "channel_id", null: false
    t.string "status", null: false
    t.text "error"
    t.integer "attempt", default: 1, null: false
    t.datetime "attempted_at", null: false
    t.index ["alert_id"], name: "index_alert_deliveries_on_alert_id"
    t.index ["channel_id", "attempted_at"], name: "index_alert_deliveries_on_channel_id_and_attempted_at"
    t.index ["channel_id"], name: "index_alert_deliveries_on_channel_id"
  end

  create_table "alerts", force: :cascade do |t|
    t.integer "monitor_id"
    t.string "kind", null: false
    t.string "title", null: false
    t.text "message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "collision_id"
    t.index ["collision_id"], name: "index_alerts_on_collision_id"
    t.index ["created_at"], name: "index_alerts_on_created_at"
    t.index ["monitor_id"], name: "index_alerts_on_monitor_id"
  end

  create_table "api_tokens", force: :cascade do |t|
    t.string "name", null: false
    t.string "token_digest", null: false
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["token_digest"], name: "index_api_tokens_on_token_digest", unique: true
  end

  create_table "deployment_collisions", force: :cascade do |t|
    t.string "host", null: false
    t.string "kind", null: false
    t.string "value", null: false
    t.json "claimants", default: [], null: false
    t.datetime "opened_at", null: false
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["host", "kind", "value"], name: "index_deployment_collisions_open", unique: true, where: "resolved_at IS NULL"
  end

  create_table "host_reports", force: :cascade do |t|
    t.integer "monitor_id", null: false
    t.datetime "reported_at", null: false
    t.string "architecture"
    t.json "containers", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["monitor_id"], name: "index_host_reports_on_monitor_id", unique: true
  end

  create_table "image_tags", force: :cascade do |t|
    t.string "repository", null: false
    t.string "tag", null: false
    t.string "digest"
    t.string "newest_tag"
    t.string "newest_major_tag"
    t.datetime "checked_at"
    t.datetime "attempted_at"
    t.string "check_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["repository", "tag"], name: "index_image_tags_on_repository_and_tag", unique: true
  end

  create_table "oidc_providers", force: :cascade do |t|
    t.string "issuer", null: false
    t.string "client_id", null: false
    t.string "client_secret", null: false
    t.string "name", default: "OIDC", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "oidc_sessions", force: :cascade do |t|
    t.integer "user_id", null: false
    t.string "oidc_sid", null: false
    t.string "session_id", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_oidc_sessions_on_expires_at"
    t.index ["oidc_sid"], name: "index_oidc_sessions_on_oidc_sid", unique: true
    t.index ["user_id"], name: "index_oidc_sessions_on_user_id"
  end

  create_table "sources", force: :cascade do |t|
    t.string "name", null: false
    t.string "path"
    t.datetime "synced_at"
    t.text "sync_errors"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "commit_sha"
    t.boolean "dirty"
    t.string "url"
    t.string "branch"
    t.text "deploy_key"
    t.string "deploy_public_key"
    t.text "host_keys"
    t.datetime "fetch_failing_since"
  end

  create_table "status_pages", force: :cascade do |t|
    t.integer "source_id", null: false
    t.string "key", null: false
    t.string "title", null: false
    t.string "host"
    t.json "lines", default: [], null: false
    t.string "defined_in", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["host"], name: "index_status_pages_on_host", unique: true
    t.index ["key"], name: "index_status_pages_on_key", unique: true
    t.index ["source_id"], name: "index_status_pages_on_source_id"
  end

  create_table "uptime_checks", force: :cascade do |t|
    t.integer "monitor_id", null: false
    t.string "status", null: false
    t.integer "latency_ms"
    t.string "message"
    t.datetime "checked_at", null: false
    t.float "value"
    t.integer "duration_ms"
    t.index ["checked_at"], name: "index_uptime_checks_on_checked_at"
    t.index ["monitor_id", "checked_at"], name: "index_uptime_checks_on_monitor_id_and_checked_at"
  end

  create_table "uptime_clocks", force: :cascade do |t|
    t.datetime "ticked_at", null: false
    t.datetime "booted_at"
  end

  create_table "uptime_monitors", force: :cascade do |t|
    t.integer "source_id", null: false
    t.string "key", null: false
    t.string "name", null: false
    t.string "kind", null: false
    t.string "target", null: false
    t.integer "interval"
    t.integer "timeout", null: false
    t.integer "retries", null: false
    t.json "options", default: {}, null: false
    t.string "defined_in", null: false
    t.datetime "retired_at"
    t.string "state", default: "pending", null: false
    t.datetime "state_changed_at"
    t.integer "consecutive_failures", default: 0, null: false
    t.datetime "last_checked_at"
    t.datetime "next_check_at"
    t.integer "last_latency_ms"
    t.string "last_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "grace", default: 0, null: false
    t.datetime "last_pushed_at"
    t.float "last_value"
    t.datetime "started_at"
    t.datetime "outage_started_at"
    t.datetime "reminded_at"
    t.datetime "hidden_at"
    t.datetime "hidden_until"
    t.boolean "hidden_until_next_push", default: false, null: false
    t.index ["kind", "target"], name: "index_uptime_monitors_on_kind_and_target"
    t.index ["next_check_at"], name: "index_uptime_monitors_on_next_check_at"
    t.index ["source_id", "key"], name: "index_uptime_monitors_on_source_id_and_key", unique: true
    t.index ["source_id"], name: "index_uptime_monitors_on_source_id"
  end

  create_table "uptime_state_changes", force: :cascade do |t|
    t.integer "monitor_id", null: false
    t.string "from_state", null: false
    t.string "to_state", null: false
    t.string "message"
    t.datetime "changed_at", null: false
    t.index ["monitor_id", "changed_at"], name: "index_uptime_state_changes_on_monitor_id_and_changed_at"
  end

  create_table "users", force: :cascade do |t|
    t.string "oidc_issuer"
    t.string "oidc_sub"
    t.string "email"
    t.string "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "password_digest"
    t.string "session_token"
    t.index ["oidc_issuer", "oidc_sub"], name: "index_users_on_oidc_issuer_and_oidc_sub", unique: true
  end

  add_foreign_key "alert_deliveries", "alert_channels", column: "channel_id"
  add_foreign_key "alert_deliveries", "alerts"
  add_foreign_key "alerts", "deployment_collisions", column: "collision_id"
  add_foreign_key "alerts", "uptime_monitors", column: "monitor_id"
  add_foreign_key "host_reports", "uptime_monitors", column: "monitor_id"
  add_foreign_key "oidc_sessions", "users"
  add_foreign_key "status_pages", "sources"
  add_foreign_key "uptime_checks", "uptime_monitors", column: "monitor_id"
  add_foreign_key "uptime_monitors", "sources"
  add_foreign_key "uptime_state_changes", "uptime_monitors", column: "monitor_id"
end
