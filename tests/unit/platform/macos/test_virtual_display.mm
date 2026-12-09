/**
 * @file tests/unit/platform/macos/test_virtual_display.mm
 * @brief Tests for macOS CGVirtualDisplay management.
 */

#ifdef __APPLE__
  // test includes
  #include "../../../tests_common.h"

  // standard includes
  #include <algorithm>
  #include <thread>

  // lib includes
  #include <CoreGraphics/CoreGraphics.h>

  // local includes
  #include "src/platform/macos/misc.h"
  #include "src/platform/macos/virtual_display.h"
  #include "src/thread_safe.h"

namespace {
  /**
   * @brief RAII guard ensuring the macOS virtual display is disabled after each test.
   */
  struct virtual_display_guard_t {
    ~virtual_display_guard_t() {
      platf::macos::virtual_display::disable();
    }
  };

  /**
   * @brief Verify that CoreGraphics has published the active display's actual mode.
   * @param display_id The display assigned by CoreGraphics.
   * @param expected The expected physical mode.
   */
  void expect_active_mode(CGDirectDisplayID display_id, const platf::macos::virtual_display::mode_t &expected) {
    auto mode = CGDisplayCopyDisplayMode(display_id);
    ASSERT_NE(mode, nullptr);
    EXPECT_EQ(CGDisplayModeGetPixelWidth(mode), expected.width);
    EXPECT_EQ(CGDisplayModeGetPixelHeight(mode), expected.height);
    CGDisplayModeRelease(mode);
  }
}  // namespace

TEST(MacosVirtualDisplayTest, PresetModesIncludeDefault1080p60) {
  const auto &modes = platf::macos::virtual_display::supported_modes();
  EXPECT_FALSE(modes.empty());
  EXPECT_NE(std::ranges::find(modes, platf::macos::virtual_display::DEFAULT_MODE), modes.end());
}

TEST(MacosVirtualDisplayTest, TraylessHostPublishesAndUpdatesVirtualDisplayMode) {
  if (!platf::macos::virtual_display::is_available()) {
    GTEST_SKIP() << "CGVirtualDisplay is unavailable in this environment.";
  }

  // Prime the mode cache before a background request, as on a running host.
  auto main_mode = CGDisplayCopyDisplayMode(CGMainDisplayID());
  ASSERT_NE(main_mode, nullptr);
  CGDisplayModeRelease(main_mode);
  platf::init_background_application();

  safe::event_t<bool> finished;
  const std::jthread request {[&] {
    auto signal_finished = util::fail_guard([&] {
      finished.raise(true);
    });
    [[maybe_unused]] const virtual_display_guard_t guard;
    const auto default_mode = platf::macos::virtual_display::DEFAULT_MODE;
    ASSERT_TRUE(platf::macos::virtual_display::enable(default_mode));
    const auto initial_id = platf::macos::virtual_display::active_display_id();
    ASSERT_TRUE(initial_id.has_value());
    EXPECT_NE(*initial_id, CGMainDisplayID());
    EXPECT_FALSE(CGDisplayIsInMirrorSet(*initial_id));
    expect_active_mode(*initial_id, default_mode);

    const auto enabled_status = platf::macos::virtual_display::status();
    EXPECT_TRUE(enabled_status.available);
    EXPECT_TRUE(enabled_status.enabled);
    EXPECT_EQ(enabled_status.display_id, *initial_id);
    EXPECT_EQ(enabled_status.current_mode, default_mode);

    const platf::macos::virtual_display::mode_t new_mode {2560, 1440, 60};
    ASSERT_TRUE(platf::macos::virtual_display::enable(new_mode));
    expect_active_mode(*initial_id, new_mode);
    const auto updated_status = platf::macos::virtual_display::status();
    EXPECT_EQ(updated_status.display_id, *initial_id);
    EXPECT_EQ(updated_status.current_mode, new_mode);

    EXPECT_TRUE(platf::macos::virtual_display::disable());
    EXPECT_FALSE(platf::macos::virtual_display::active_display_id().has_value());
    EXPECT_FALSE(platf::macos::virtual_display::status().enabled);
  }};
  platf::run_background_event_loop(finished);
}
#endif
