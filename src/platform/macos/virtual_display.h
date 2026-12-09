/**
 * @file src/platform/macos/virtual_display.h
 * @brief Declarations for macOS CGVirtualDisplay management.
 */
#pragma once

// standard includes
#include <cstdint>
#include <optional>
#include <string_view>
#include <vector>

namespace platf::macos::virtual_display {
  /** @brief Stable SideLantern device identifier assigned to the macOS virtual display. */
  inline constexpr std::string_view VIRTUAL_DISPLAY_ID = "macos-virtual-sidelantern";

  /** @brief Display resolution and refresh rate mode for the virtual display. */
  struct mode_t {
    unsigned int width {0};  ///< Pixel width of the virtual display mode.
    unsigned int height {0};  ///< Pixel height of the virtual display mode.
    unsigned int refresh_rate {60};  ///< Refresh rate in Hz.

    /** @brief Compare two modes by dimensions and refresh rate. */
    bool operator==(const mode_t &) const = default;
  };

  /** @brief Current availability, attachment state, and supported modes of the macOS virtual display. */
  struct status_t {
    bool available {false};  ///< Whether CoreGraphics CGVirtualDisplay classes are available at runtime.
    bool enabled {false};  ///< Whether SideLantern currently owns an active virtual display.
    std::uint32_t display_id {0};  ///< Active CoreGraphics display ID, or zero when disabled.
    std::optional<mode_t> current_mode;  ///< Active display mode, if enabled.
    std::vector<mode_t> modes;  ///< Supported resolution and refresh-rate presets.
  };

  /** @brief Default virtual display mode used when no preference is stored. */
  inline constexpr mode_t DEFAULT_MODE {1920, 1080, 60};

  /**
   * @brief Report whether `CGVirtualDisplay` is available in the current macOS runtime.
   * @return True when all required private CoreGraphics classes are present.
   */
  [[nodiscard]] bool is_available();

  /**
   * @brief List preset modes supported by the SideLantern virtual display.
   * @return Ordered list of preset display modes.
   */
  [[nodiscard]] const std::vector<mode_t> &supported_modes();

  /**
   * @brief Read the current virtual display status and supported modes.
   * @return Snapshot of availability, attachment state, active ID, and modes.
   */
  [[nodiscard]] status_t status();

  /**
   * @brief Return the active CoreGraphics display ID owned by SideLantern, if any.
   * @return Active `CGDirectDisplayID`, or `std::nullopt` when disabled.
   */
  [[nodiscard]] std::optional<std::uint32_t> active_display_id();

  /**
   * @brief Create or update the SideLantern virtual display with the requested mode.
   * @param requested_mode Optional width, height, and refresh rate; defaults to 1920x1080@60Hz.
   * @return True if the virtual display is active with valid settings.
   */
  [[nodiscard]] bool enable(std::optional<mode_t> requested_mode = std::nullopt);

  /**
   * @brief Destroy the SideLantern-owned virtual display if currently active.
   * @return True after the virtual display has been released.
   */
  bool disable();
}  // namespace platf::macos::virtual_display
