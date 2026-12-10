/**
 * @file src/platform/macos/lock_screen.h
 * @brief Declarations for macOS lock-screen detection, display wake, and local RFB auto-unlock.
 */
#pragma once

// standard includes
#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace platf::macos::lock_screen {
  /** @brief Default loopback TCP port used by macOS Screen Sharing (RFB). */
  inline constexpr std::uint16_t DEFAULT_RFB_PORT = 5900;

  /** @brief Default non-blocking TCP probe timeout in milliseconds. */
  inline constexpr int DEFAULT_PROBE_TIMEOUT_MS = 300;

  /** @brief Default socket connect and I/O timeout in milliseconds for RFB unlock. */
  inline constexpr int DEFAULT_RFB_IO_TIMEOUT_MS = 3000;

  /** @brief Default delay in milliseconds after sending the wake KeyEvent before typing the password. */
  inline constexpr int DEFAULT_WAKE_KEY_DELAY_MS = 500;

  /** @brief Default delay in milliseconds after clearing residual input before typing the password. */
  inline constexpr int DEFAULT_CLEAR_INPUT_DELAY_MS = 100;

  /** @brief Default interval in milliseconds between consecutive RFB key events. */
  inline constexpr int DEFAULT_KEY_INTERVAL_MS = 15;

  /** @brief Default maximum wait duration in milliseconds while polling unlock completion. */
  inline constexpr int DEFAULT_UNLOCK_POLL_TIMEOUT_MS = 6000;

  /** @brief Default polling interval in milliseconds while waiting for unlock completion. */
  inline constexpr int DEFAULT_UNLOCK_POLL_INTERVAL_MS = 150;

  /** @brief Machine-readable outcome of a macOS lock-screen unlock attempt. */
  enum class unlock_result_e {
    ok,  ///< Screen unlocked successfully.
    already_unlocked,  ///< Screen was already unlocked; display was woken.
    invalid_request,  ///< Request parameters were invalid (for example, empty password).
    invalid_credentials,  ///< Local RFB Security Type 30 authentication rejected the credentials.
    screen_sharing_disabled,  ///< Local Screen Sharing (127.0.0.1:5900) is disabled or unreachable.
    still_locked,  ///< Keystrokes were sent but the screen remained locked past the poll timeout.
  };

  /** @brief Snapshot of macOS lock-screen state and Screen Sharing reachability. */
  struct status_t {
    bool locked {false};  ///< True when the current console session is locked.
    bool unlock_supported {false};  ///< True when local Screen Sharing (RFB) is reachable on loopback.
  };

  /** @brief Outcome returned by an unlock attempt. */
  struct unlock_outcome_t {
    unlock_result_e result {unlock_result_e::still_locked};  ///< Machine-readable outcome classification.
    bool unlocked {false};  ///< True when the screen is unlocked after the operation.
    bool locked {true};  ///< True when the screen remains locked after the operation.
  };

  /** @brief Options and test hooks controlling RFB unlock behavior. */
  struct unlock_options_t {
    std::uint16_t port {DEFAULT_RFB_PORT};  ///< Loopback TCP port on 127.0.0.1 (configurable for unit tests).
    int probe_timeout_ms {DEFAULT_PROBE_TIMEOUT_MS};  ///< Connect timeout for Screen Sharing availability probes.
    int io_timeout_ms {DEFAULT_RFB_IO_TIMEOUT_MS};  ///< Connect and read/write timeout for RFB handshake and I/O.
    int wake_key_delay_ms {DEFAULT_WAKE_KEY_DELAY_MS};  ///< Delay after wake KeyEvent before sending password keys.
    int clear_input_delay_ms {DEFAULT_CLEAR_INPUT_DELAY_MS};  ///< Delay after clearing the password field before typing.
    int key_interval_ms {DEFAULT_KEY_INTERVAL_MS};  ///< Delay between consecutive RFB key presses.
    int poll_timeout_ms {DEFAULT_UNLOCK_POLL_TIMEOUT_MS};  ///< Maximum duration to poll lock state after typing.
    int poll_interval_ms {DEFAULT_UNLOCK_POLL_INTERVAL_MS};  ///< Interval between lock-state polls.
    std::function<bool()> is_locked_fn;  ///< Optional override for querying lock state in unit tests.
    std::function<void()> wake_display_fn;  ///< Optional override for waking display in unit tests.
  };

  /**
   * @brief Check whether the current macOS console session is locked.
   *
   * Uses `CGSessionCopyCurrentDictionary()` and reads `CGSSessionScreenIsLocked`.
   *
   * @return True when the macOS lock screen is active.
   */
  [[nodiscard]] bool is_screen_locked();

  /**
   * @brief Wake the macOS display using an IOKit user activity assertion.
   *
   * Calls `IOPMAssertionDeclareUserActivity` with `kIOPMUserActiveLocal`.
   */
  void wake_display();

  /**
   * @brief Probe whether macOS Screen Sharing is accepting connections on 127.0.0.1.
   *
   * @param port Loopback TCP port to probe (defaults to 5900).
   * @param timeout_ms Non-blocking connect timeout in milliseconds (defaults to 300ms).
   * @return True when a TCP connection to 127.0.0.1 succeeds within the timeout.
   */
  [[nodiscard]] bool probe_screen_sharing(std::uint16_t port = DEFAULT_RFB_PORT, int timeout_ms = DEFAULT_PROBE_TIMEOUT_MS);

  /**
   * @brief Return the current macOS user's short login name.
   *
   * @return Short username of the current effective user, or an empty string if unavailable.
   */
  [[nodiscard]] std::string current_username();

  /**
   * @brief Query current macOS lock-screen state and Screen Sharing reachability.
   *
   * @param options Optional overrides for loopback port, probe timeout, and lock-state hook.
   * @return Current lock-screen status snapshot.
   */
  [[nodiscard]] status_t query_status(const unlock_options_t &options = {});

  /**
   * @brief Convert a UTF-8 string into a sequence of X11 keysyms for RFB KeyEvent messages.
   *
   * ASCII printable characters (0x20..0x7E) and Latin-1 characters (0xA0..0xFF) map directly to
   * their code point values; other Unicode code points map to `0x01000000 | codepoint`.
   *
   * @param text UTF-8 encoded text to convert.
   * @return Ordered list of X11 keysyms.
   */
  [[nodiscard]] std::vector<std::uint32_t> utf8_to_x11_keysyms(std::string_view text);

  /**
   * @brief Attempt to unlock the macOS lock screen via local RFB Security Type 30 (Apple DH / ARD).
   *
   * Connects exclusively to `127.0.0.1`, performs RFB `003.008` and Security Type 30 DH
   * authentication, sends wake + password + Return KeyEvents, cleanses all secret buffers with
   * `OPENSSL_cleanse`, and polls until unlocked or timed out.
   *
   * @param password User account password (never logged or persisted).
   * @param username Optional macOS username; defaults to the current user when empty.
   * @param options Optional port, timeout, and test hook configuration.
   * @return Unlock outcome classification and resulting lock state.
   */
  [[nodiscard]] unlock_outcome_t unlock_with_rfb(
    std::string_view password,
    std::string_view username = {},
    const unlock_options_t &options = {}
  );

  /**
   * @brief Map an `unlock_result_e` value to its wire-protocol reason string.
   *
   * @param result Outcome enum value.
   * @return Stable snake_case reason string.
   */
  [[nodiscard]] std::string_view unlock_result_reason(unlock_result_e result);

#ifdef SUNSHINE_TESTS
  namespace test_support {
    /**
     * @brief Install test options used by nvhttp lock-screen endpoints during unit tests.
     *
     * @param options Options override, or `std::nullopt` to restore production defaults.
     */
    void set_default_options(std::optional<unlock_options_t> options);

    /**
     * @brief Return the active options for nvhttp lock-screen endpoints.
     *
     * @return Configured test override or production default options.
     */
    [[nodiscard]] unlock_options_t active_options();
  }  // namespace test_support
#endif
}  // namespace platf::macos::lock_screen
