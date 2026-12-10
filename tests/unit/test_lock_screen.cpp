/**
 * @file tests/unit/test_lock_screen.cpp
 * @brief Unit tests for macOS display wake-and-wait and removal of blocking RFB lock-screen endpoints.
 */

// test includes
#include "../certificate_test_utils.h"
#include "../tests_common.h"

// standard includes
#include <atomic>
#include <filesystem>
#include <fstream>
#include <string>

// local includes
#include <src/config.h>
#include <src/crypto.h>
#include <src/nvhttp.h>
#ifdef __APPLE__
  #include <src/platform/macos/lock_screen.h>
#endif

#ifdef __APPLE__
namespace fs = std::filesystem;

namespace {
  /** @brief Write a text fixture file to disk. */
  void write_fixture(const fs::path &path, const std::string &content) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    ASSERT_TRUE(out.is_open());
    out << content;
  }
}  // namespace

TEST(MacOsLockScreenTest, WakeDisplayAndWaitReturnsImmediatelyWhenAwake) {
  std::atomic<int> wake_count {0};
  std::atomic<int> poll_count {0};

  platf::macos::lock_screen::wake_options_t opts;
  opts.timeout_ms = 500;
  opts.poll_interval_ms = 50;
  opts.wake_display_fn = [&]() {
    wake_count.fetch_add(1);
  };
  opts.is_display_asleep_fn = [&]() {
    poll_count.fetch_add(1);
    return false;
  };

  EXPECT_TRUE(platf::macos::lock_screen::wake_display_and_wait(opts));
  EXPECT_EQ(wake_count.load(), 1);
  EXPECT_EQ(poll_count.load(), 1);
}

TEST(MacOsLockScreenTest, WakeDisplayAndWaitPollsUntilDisplayWakes) {
  std::atomic<int> wake_count {0};
  std::atomic<int> poll_count {0};

  platf::macos::lock_screen::wake_options_t opts;
  opts.timeout_ms = 500;
  opts.poll_interval_ms = 5;
  opts.wake_display_fn = [&]() {
    wake_count.fetch_add(1);
  };
  opts.is_display_asleep_fn = [&]() {
    return poll_count.fetch_add(1) < 3;
  };

  EXPECT_TRUE(platf::macos::lock_screen::wake_display_and_wait(opts));
  EXPECT_EQ(wake_count.load(), 1);
  EXPECT_GE(poll_count.load(), 4);
}

TEST(MacOsLockScreenTest, WakeDisplayAndWaitReturnsFalseOnTimeout) {
  std::atomic<int> wake_count {0};

  platf::macos::lock_screen::wake_options_t opts;
  opts.timeout_ms = 30;
  opts.poll_interval_ms = 5;
  opts.wake_display_fn = [&]() {
    wake_count.fetch_add(1);
  };
  opts.is_display_asleep_fn = []() {
    return true;
  };

  EXPECT_FALSE(platf::macos::lock_screen::wake_display_and_wait(opts));
  EXPECT_EQ(wake_count.load(), 1);
}

/** @brief End-to-end mTLS HTTPS tests verifying legacy RFB lock-screen endpoints are removed. */
class LockScreenHttpsTest: public BaseTest {
protected:
  /** @brief Isolate client auth state and reset wake test options. */
  void SetUp() override {
    BaseTest::SetUp();
    original_state_file_ = config::nvhttp.file_state;
    original_fresh_state_ = config::sunshine.flags[config::flag::FRESH_STATE];
    fixture_dir_ = fs::path {SUNSHINE_TEST_BIN_DIR} / "lock_screen_https_test";
    fs::create_directories(fixture_dir_);
    state_file_ = fixture_dir_ / "state.json";

    config::nvhttp.file_state = state_file_.string();
    config::sunshine.flags[config::flag::FRESH_STATE] = false;
    nvhttp::test_support::reset_client_state();
    platf::macos::lock_screen::test_support::set_default_wake_options(std::nullopt);
  }

  /** @brief Restore client auth state, wake options, and clean up temp fixtures. */
  void TearDown() override {
    platf::macos::lock_screen::test_support::set_default_wake_options(std::nullopt);
    nvhttp::test_support::reset_client_state();
    config::nvhttp.file_state = original_state_file_;
    config::sunshine.flags[config::flag::FRESH_STATE] = original_fresh_state_;
    std::error_code ec;
    fs::remove_all(fixture_dir_, ec);
    BaseTest::TearDown();
  }

  fs::path fixture_dir_;  ///< Temporary directory for TLS cert fixtures.
  fs::path state_file_;  ///< Isolated client state file.
  std::string original_state_file_;  ///< Restored after test.
  bool original_fresh_state_ {false};  ///< Restored after test.
};

TEST_F(LockScreenHttpsTest, LegacyLockScreenEndpointsAreNotRegistered) {
  const auto server_creds = crypto::gen_creds("Sunshine lock-screen test host", 2048);

  const auto server_cert = fixture_dir_ / "server.pem";
  const auto server_key = fixture_dir_ / "server.key";
  write_fixture(server_cert, server_creds.x509);
  write_fixture(server_key, server_creds.pkey);

  std::shared_ptr<SimpleWeb::ScopeRunner> scope;
  auto https_server = nvhttp::test_support::make_https_server(server_cert.string(), server_key.string(), scope, true);

  EXPECT_NE(https_server->resource.find("^/sidelantern/v1/manual-video$"), https_server->resource.end());
  EXPECT_EQ(https_server->resource.find("^/sidelantern/v1/lock-screen$"), https_server->resource.end());
  EXPECT_EQ(https_server->resource.find("^/sidelantern/v1/lock-screen/unlock$"), https_server->resource.end());
}
#endif
