/**
 * @file tests/unit/platform/macos/test_appdata.cpp
 * @brief Tests for macOS engine configuration directory resolution.
 */

#ifdef __APPLE__
  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <cstdlib>
  #include <filesystem>
  #include <optional>
  #include <string>

  // local includes
  #include "src/platform/common.h"

namespace {
  /**
   * @brief RAII guard that saves and restores an environment variable.
   */
  class env_guard_t {
  public:
    /**
     * @brief Capture the current value of an environment variable.
     * @param name Environment variable name to preserve.
     */
    explicit env_guard_t(const char *name):
        name_ {name} {
      if (const char *existing = std::getenv(name_)) {
        previous_ = existing;
      }
    }

    /**
     * @brief Restore the original environment variable state.
     */
    ~env_guard_t() {
      if (previous_) {
        setenv(name_, previous_->c_str(), 1);
      } else {
        unsetenv(name_);
      }
    }

  private:
    const char *name_;  ///< Guarded environment variable name.
    std::optional<std::string> previous_;  ///< Original value before the test modified it.
  };
}  // namespace

TEST(MacosAppdataTest, UsesAbsoluteSideLanternConfigDirOverride) {
  const env_guard_t guard {"SIDELANTERN_ENGINE_CONFIG_DIR"};
  const std::filesystem::path expected {"/tmp/sidelantern-macos-test-config"};
  ASSERT_EQ(setenv("SIDELANTERN_ENGINE_CONFIG_DIR", expected.c_str(), 1), 0);

  EXPECT_EQ(platf::appdata(), expected);
}

TEST(MacosAppdataTest, IgnoresEmptyOrRelativeSideLanternConfigDirOverride) {
  const env_guard_t guard {"SIDELANTERN_ENGINE_CONFIG_DIR"};
  const env_guard_t home_guard {"HOME"};
  ASSERT_EQ(setenv("HOME", "/tmp/sidelantern-macos-test-home", 1), 0);
  const std::filesystem::path expected_default {"/tmp/sidelantern-macos-test-home/.config/sunshine"};

  ASSERT_EQ(setenv("SIDELANTERN_ENGINE_CONFIG_DIR", "", 1), 0);
  EXPECT_EQ(platf::appdata(), expected_default);

  ASSERT_EQ(setenv("SIDELANTERN_ENGINE_CONFIG_DIR", "relative/config", 1), 0);
  EXPECT_EQ(platf::appdata(), expected_default);
}
#endif
