/**
 * @file src/platform/macos/lock_screen.mm
 * @brief Definitions for macOS lock-screen detection, display wake, and local RFB auto-unlock.
 */

// standard includes
#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <thread>
#include <vector>

// platform includes
#include <arpa/inet.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CGSession.h>
#include <fcntl.h>
#import <Foundation/Foundation.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pwd.h>
#include <sys/socket.h>
#include <unistd.h>

// lib includes
#include <openssl/bn.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/rand.h>

// local includes
#include "lock_screen.h"
#include "src/logging.h"
#include "src/utility.h"

namespace platf::macos::lock_screen {
  namespace {
    constexpr std::string_view RFB_CLIENT_VERSION = "RFB 003.008\n";
    constexpr std::uint8_t RFB_SECURITY_TYPE_APPLE_DH = 30;
    constexpr std::uint8_t RFB_MSG_FRAMEBUFFER_UPDATE_REQUEST = 3;
    constexpr std::uint8_t RFB_MSG_KEY_EVENT = 4;
    constexpr std::uint32_t X11_KEYSYM_BACKSPACE = 0xFF08;
    constexpr std::uint32_t X11_KEYSYM_RETURN = 0xFF0D;
    constexpr std::uint32_t X11_KEYSYM_ESCAPE = 0xFF1B;
    constexpr std::uint32_t X11_KEYSYM_SHIFT_L = 0xFFE1;
    constexpr std::uint32_t X11_KEYSYM_SUPER_L = 0xFFEB;
    constexpr std::size_t ARD_FIELD_SIZE = 64;
    constexpr std::size_t ARD_BLOCK_SIZE = ARD_FIELD_SIZE * 2;
    constexpr std::uint16_t MIN_DH_KEY_LENGTH = 16;
    constexpr std::uint16_t MAX_DH_KEY_LENGTH = 1024;
    constexpr std::uint32_t MAX_SERVER_NAME_LENGTH = 65536;

    /** @brief RAII wrapper for a POSIX file descriptor. */
    class scoped_fd_t {
    public:
      /** @brief Construct an empty descriptor wrapper. */
      scoped_fd_t() noexcept = default;

      /** @brief Construct owning the given file descriptor. */
      explicit scoped_fd_t(int fd) noexcept:
          fd_(fd) {}

      /** @brief Close the owned descriptor on destruction. */
      ~scoped_fd_t() {
        reset();
      }

      scoped_fd_t(const scoped_fd_t &) = delete;
      scoped_fd_t &operator=(const scoped_fd_t &) = delete;

      /** @brief Move-construct ownership of a descriptor. */
      scoped_fd_t(scoped_fd_t &&other) noexcept:
          fd_(other.fd_) {
        other.fd_ = -1;
      }

      /** @brief Move-assign ownership of a descriptor. */
      scoped_fd_t &operator=(scoped_fd_t &&other) noexcept {
        if (this != &other) {
          reset();
          fd_ = other.fd_;
          other.fd_ = -1;
        }
        return *this;
      }

      /** @brief Return the raw file descriptor. */
      [[nodiscard]] int get() const noexcept {
        return fd_;
      }

      /** @brief Close the current descriptor and adopt a new one. */
      void reset(int fd = -1) noexcept {
        if (fd_ >= 0) {
          ::close(fd_);
        }
        fd_ = fd;
      }

    private:
      int fd_ {-1};  ///< Owned POSIX socket descriptor.
    };

    /** @brief Read a big-endian 16-bit unsigned integer from two bytes. */
    std::uint16_t read_be16(const std::uint8_t *data) {
      return static_cast<std::uint16_t>((static_cast<std::uint16_t>(data[0]) << 8) | data[1]);
    }

    /** @brief Read a big-endian 32-bit unsigned integer from four bytes. */
    std::uint32_t read_be32(const std::uint8_t *data) {
      return (static_cast<std::uint32_t>(data[0]) << 24) |
             (static_cast<std::uint32_t>(data[1]) << 16) |
             (static_cast<std::uint32_t>(data[2]) << 8) |
             static_cast<std::uint32_t>(data[3]);
    }

    /** @brief Write a big-endian 32-bit unsigned integer into four bytes. */
    void write_be32(std::uint8_t *out, std::uint32_t value) {
      out[0] = static_cast<std::uint8_t>((value >> 24) & 0xFF);
      out[1] = static_cast<std::uint8_t>((value >> 16) & 0xFF);
      out[2] = static_cast<std::uint8_t>((value >> 8) & 0xFF);
      out[3] = static_cast<std::uint8_t>(value & 0xFF);
    }

    /** @brief Compute remaining milliseconds until deadline, clamped at zero. */
    int remaining_ms(std::chrono::steady_clock::time_point deadline) {
      const auto now = std::chrono::steady_clock::now();
      if (now >= deadline) {
        return 0;
      }
      const auto diff = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count();
      return static_cast<int>(std::max<std::int64_t>(1, diff));
    }

    /**
     * @brief Connect a non-blocking IPv4 TCP socket exclusively to 127.0.0.1.
     *
     * @param port Loopback TCP port.
     * @param timeout_ms Maximum connect wait in milliseconds.
     * @return Connected non-blocking socket descriptor, or an empty `scoped_fd_t` on failure.
     */
    scoped_fd_t connect_loopback(std::uint16_t port, int timeout_ms) {
      if (port == 0) {
        return {};
      }
      scoped_fd_t fd(::socket(AF_INET, SOCK_STREAM, 0));
      if (fd.get() < 0) {
        return {};
      }

      int nosigpipe = 1;
      ::setsockopt(fd.get(), SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, sizeof(nosigpipe));
      int nodelay = 1;
      ::setsockopt(fd.get(), IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));

      const int flags = ::fcntl(fd.get(), F_GETFL, 0);
      if (flags < 0 || ::fcntl(fd.get(), F_SETFL, flags | O_NONBLOCK) < 0) {
        return {};
      }

      sockaddr_in addr {};
      addr.sin_family = AF_INET;
      addr.sin_port = htons(port);
      addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

      const int rc = ::connect(fd.get(), reinterpret_cast<const sockaddr *>(&addr), sizeof(addr));
      if (rc == 0) {
        return fd;
      }
      if (errno != EINPROGRESS) {
        return {};
      }

      const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(std::max(1, timeout_ms));
      while (true) {
        pollfd pfd {};
        pfd.fd = fd.get();
        pfd.events = POLLOUT;
        const int wait_ms = remaining_ms(deadline);
        if (wait_ms <= 0) {
          return {};
        }
        const int ready = ::poll(&pfd, 1, wait_ms);
        if (ready < 0) {
          if (errno == EINTR) {
            continue;
          }
          return {};
        }
        if (ready == 0) {
          return {};
        }
        int so_error = 0;
        socklen_t len = sizeof(so_error);
        if (::getsockopt(fd.get(), SOL_SOCKET, SO_ERROR, &so_error, &len) != 0 || so_error != 0) {
          return {};
        }
        return fd;
      }
    }

    /** @brief Read an exact number of bytes from a non-blocking socket before timeout. */
    bool read_exact(int fd, std::uint8_t *buf, std::size_t size, int timeout_ms) {
      const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(std::max(1, timeout_ms));
      std::size_t offset = 0;
      while (offset < size) {
        const ssize_t n = ::recv(fd, buf + offset, size - offset, 0);
        if (n > 0) {
          offset += static_cast<std::size_t>(n);
          continue;
        }
        if (n == 0) {
          return false;
        }
        if (errno == EINTR) {
          continue;
        }
        if (errno != EAGAIN && errno != EWOULDBLOCK) {
          return false;
        }
        pollfd pfd {};
        pfd.fd = fd;
        pfd.events = POLLIN;
        const int wait_ms = remaining_ms(deadline);
        if (wait_ms <= 0) {
          return false;
        }
        const int ready = ::poll(&pfd, 1, wait_ms);
        if (ready < 0) {
          if (errno == EINTR) {
            continue;
          }
          return false;
        }
        if (ready == 0) {
          return false;
        }
      }
      return true;
    }

    /** @brief Write all bytes to a non-blocking socket before timeout. */
    bool write_all(int fd, const std::uint8_t *buf, std::size_t size, int timeout_ms) {
      const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(std::max(1, timeout_ms));
      std::size_t offset = 0;
      while (offset < size) {
        const ssize_t n = ::send(fd, buf + offset, size - offset, 0);
        if (n > 0) {
          offset += static_cast<std::size_t>(n);
          continue;
        }
        if (n == 0) {
          return false;
        }
        if (errno == EINTR) {
          continue;
        }
        if (errno != EAGAIN && errno != EWOULDBLOCK) {
          return false;
        }
        pollfd pfd {};
        pfd.fd = fd;
        pfd.events = POLLOUT;
        const int wait_ms = remaining_ms(deadline);
        if (wait_ms <= 0) {
          return false;
        }
        const int ready = ::poll(&pfd, 1, wait_ms);
        if (ready < 0) {
          if (errno == EINTR) {
            continue;
          }
          return false;
        }
        if (ready == 0) {
          return false;
        }
      }
      return true;
    }

    /** @brief Send one RFB KeyEvent (down or up) for the given X11 keysym. */
    bool send_key_event(int fd, bool down, std::uint32_t keysym, int timeout_ms) {
      std::array<std::uint8_t, 8> msg {};
      msg[0] = RFB_MSG_KEY_EVENT;
      msg[1] = down ? 1 : 0;
      msg[2] = 0;
      msg[3] = 0;
      write_be32(msg.data() + 4, keysym);
      const bool ok = write_all(fd, msg.data(), msg.size(), timeout_ms);
      OPENSSL_cleanse(msg.data(), msg.size());
      return ok;
    }

    /** @brief Send key-down followed by key-up for one X11 keysym. */
    bool send_key_press(int fd, std::uint32_t keysym, int timeout_ms) {
      return send_key_event(fd, true, keysym, timeout_ms) && send_key_event(fd, false, keysym, timeout_ms);
    }

    /** @brief Return whether an X11 keysym on a US keyboard layout requires Shift. */
    bool requires_shift_modifier(std::uint32_t keysym) {
      if (keysym >= 'A' && keysym <= 'Z') {
        return true;
      }
      switch (keysym) {
        case '~':
        case '!':
        case '@':
        case '#':
        case '$':
        case '%':
        case '^':
        case '&':
        case '*':
        case '(':
        case ')':
        case '_':
        case '+':
        case '{':
        case '}':
        case '|':
        case ':':
        case '"':
        case '<':
        case '>':
        case '?':
          return true;
        default:
          return false;
      }
    }

    /** @brief Send one typed character keysym, wrapping shifted symbols with Shift_L. */
    bool send_character_key(int fd, std::uint32_t keysym, int timeout_ms) {
      if (!requires_shift_modifier(keysym)) {
        return send_key_press(fd, keysym, timeout_ms);
      }
      return send_key_event(fd, true, X11_KEYSYM_SHIFT_L, timeout_ms) &&
             send_key_press(fd, keysym, timeout_ms) &&
             send_key_event(fd, false, X11_KEYSYM_SHIFT_L, timeout_ms);
    }

    /** @brief Send a minimal 1x1 FramebufferUpdateRequest to activate macOS Screen Sharing input. */
    bool send_minimal_framebuffer_update_request(int fd, int timeout_ms) {
      std::array<std::uint8_t, 10> msg {
        RFB_MSG_FRAMEBUFFER_UPDATE_REQUEST,
        1,  // incremental
        0,
        0,  // x = 0
        0,
        0,  // y = 0
        0,
        1,  // width = 1
        0,
        1,  // height = 1
      };
      return write_all(fd, msg.data(), msg.size(), timeout_ms);
    }

    /** @brief Clear any residual text in the macOS lock-screen password field before typing. */
    bool clear_lock_screen_input(int fd, int timeout_ms, int key_interval_ms) {
      const auto pause = [&]() {
        if (key_interval_ms > 0) {
          std::this_thread::sleep_for(std::chrono::milliseconds(key_interval_ms));
        }
      };
      if (!send_key_press(fd, X11_KEYSYM_ESCAPE, timeout_ms)) {
        return false;
      }
      pause();
      if (!send_key_event(fd, true, X11_KEYSYM_SUPER_L, timeout_ms) ||
          !send_key_press(fd, 'a', timeout_ms) ||
          !send_key_event(fd, false, X11_KEYSYM_SUPER_L, timeout_ms)) {
        return false;
      }
      pause();
      return send_key_press(fd, X11_KEYSYM_BACKSPACE, timeout_ms);
    }

    /**
     * @brief Compute Apple DH (Security Type 30) encrypted credentials and client public key.
     *
     * @param generator Server DH generator `g`.
     * @param prime Server DH modulus `p` (big-endian bytes).
     * @param server_pub Server DH public key `B` (big-endian bytes).
     * @param username macOS username to embed in the 128-byte ARD credential block.
     * @param password macOS password to embed in the 128-byte ARD credential block.
     * @param out_ciphertext Receives the 128-byte AES-128-ECB ciphertext.
     * @param out_client_pub Receives the big-endian client public key padded to `prime.size()`.
     * @return True on success.
     */
    bool compute_ard_auth(
      std::uint16_t generator,
      const std::vector<std::uint8_t> &prime,
      const std::vector<std::uint8_t> &server_pub,
      std::string_view username,
      std::string_view password,
      std::array<std::uint8_t, ARD_BLOCK_SIZE> &out_ciphertext,
      std::vector<std::uint8_t> &out_client_pub
    ) {
      if (generator < 2 || prime.size() < MIN_DH_KEY_LENGTH || prime.size() > MAX_DH_KEY_LENGTH || server_pub.size() != prime.size()) {
        return false;
      }

      const std::size_t key_len = prime.size();
      BN_CTX *bn_ctx = BN_CTX_new();
      BIGNUM *g = BN_new();
      BIGNUM *p = BN_bin2bn(prime.data(), static_cast<int>(key_len), nullptr);
      BIGNUM *p_minus_2 = BN_new();
      BIGNUM *server_pub_bn = BN_bin2bn(server_pub.data(), static_cast<int>(key_len), nullptr);
      BIGNUM *priv_bn = BN_new();
      BIGNUM *client_pub_bn = BN_new();
      BIGNUM *shared_bn = BN_new();

      auto bn_guard = util::fail_guard([&]() {
        BN_clear_free(shared_bn);
        BN_clear_free(client_pub_bn);
        BN_clear_free(priv_bn);
        BN_clear_free(server_pub_bn);
        BN_clear_free(p_minus_2);
        BN_clear_free(p);
        BN_clear_free(g);
        BN_CTX_free(bn_ctx);
      });

      if (!bn_ctx || !g || !p || !p_minus_2 || !server_pub_bn || !priv_bn || !client_pub_bn || !shared_bn) {
        return false;
      }
      if (BN_set_word(g, generator) != 1) {
        return false;
      }
      if (!BN_copy(p_minus_2, p) || BN_sub_word(p_minus_2, 2) != 1 || BN_is_zero(p_minus_2) || BN_is_negative(p_minus_2)) {
        return false;
      }
      if (BN_rand_range(priv_bn, p_minus_2) != 1 || BN_add_word(priv_bn, 2) != 1) {
        return false;
      }
      if (BN_mod_exp(client_pub_bn, g, priv_bn, p, bn_ctx) != 1) {
        return false;
      }
      if (BN_mod_exp(shared_bn, server_pub_bn, priv_bn, p, bn_ctx) != 1) {
        return false;
      }

      out_client_pub.assign(key_len, 0);
      std::vector<std::uint8_t> shared_secret(key_len, 0);
      std::array<std::uint8_t, 16> aes_key {};
      std::array<std::uint8_t, ARD_BLOCK_SIZE> plaintext {};

      auto secret_guard = util::fail_guard([&]() {
        if (!shared_secret.empty()) {
          OPENSSL_cleanse(shared_secret.data(), shared_secret.size());
        }
        OPENSSL_cleanse(aes_key.data(), aes_key.size());
        OPENSSL_cleanse(plaintext.data(), plaintext.size());
      });

      if (BN_bn2binpad(client_pub_bn, out_client_pub.data(), static_cast<int>(key_len)) != static_cast<int>(key_len)) {
        return false;
      }
      if (BN_bn2binpad(shared_bn, shared_secret.data(), static_cast<int>(key_len)) != static_cast<int>(key_len)) {
        return false;
      }

      unsigned int md_len = 0;
      if (EVP_Digest(shared_secret.data(), shared_secret.size(), aes_key.data(), &md_len, EVP_md5(), nullptr) != 1 || md_len != aes_key.size()) {
        return false;
      }

      const std::size_t user_copy = std::min<std::size_t>(username.size(), ARD_FIELD_SIZE - 1);
      const std::size_t pass_copy = std::min<std::size_t>(password.size(), ARD_FIELD_SIZE - 1);
      if (user_copy > 0) {
        std::memcpy(plaintext.data(), username.data(), user_copy);
      }
      if (pass_copy > 0) {
        std::memcpy(plaintext.data() + ARD_FIELD_SIZE, password.data(), pass_copy);
      }

      EVP_CIPHER_CTX *cipher_ctx = EVP_CIPHER_CTX_new();
      auto cipher_guard = util::fail_guard([&]() {
        EVP_CIPHER_CTX_free(cipher_ctx);
      });
      if (!cipher_ctx) {
        return false;
      }

      int out_len = 0;
      int final_len = 0;
      if (EVP_EncryptInit_ex(cipher_ctx, EVP_aes_128_ecb(), nullptr, aes_key.data(), nullptr) != 1) {
        return false;
      }
      if (EVP_CIPHER_CTX_set_padding(cipher_ctx, 0) != 1) {
        return false;
      }
      if (EVP_EncryptUpdate(cipher_ctx, out_ciphertext.data(), &out_len, plaintext.data(), static_cast<int>(plaintext.size())) != 1) {
        return false;
      }
      if (EVP_EncryptFinal_ex(cipher_ctx, out_ciphertext.data() + out_len, &final_len) != 1) {
        return false;
      }
      return static_cast<std::size_t>(out_len + final_len) == ARD_BLOCK_SIZE;
    }

#ifdef SUNSHINE_TESTS
    std::mutex &test_options_mutex() {
      static std::mutex mutex;
      return mutex;
    }

    std::optional<unlock_options_t> &test_options_storage() {
      static std::optional<unlock_options_t> options;
      return options;
    }
#endif
  }  // namespace

  bool is_screen_locked() {
    CFDictionaryRef session = CGSessionCopyCurrentDictionary();
    if (!session) {
      return false;
    }
    auto release_guard = util::fail_guard([&]() {
      CFRelease(session);
    });
    const void *value = CFDictionaryGetValue(session, CFSTR("CGSSessionScreenIsLocked"));
    if (!value || CFGetTypeID(value) != CFBooleanGetTypeID()) {
      return false;
    }
    return CFBooleanGetValue(static_cast<CFBooleanRef>(value));
  }

  void wake_display() {
    static std::mutex wake_mutex;
    static IOPMAssertionID assertion_id = kIOPMNullAssertionID;
    std::lock_guard lock {wake_mutex};
    const IOReturn rc = IOPMAssertionDeclareUserActivity(
      CFSTR("SideLantern remote display wake"),
      kIOPMUserActiveLocal,
      &assertion_id
    );
    if (rc != kIOReturnSuccess) {
      BOOST_LOG(warning) << "IOPMAssertionDeclareUserActivity failed with status " << rc;
    }
  }

  bool probe_screen_sharing(std::uint16_t port, int timeout_ms) {
    scoped_fd_t fd = connect_loopback(port, timeout_ms);
    return fd.get() >= 0;
  }

  std::string current_username() {
    if (const passwd *pw = ::getpwuid(::geteuid()); pw && pw->pw_name && pw->pw_name[0] != '\0') {
      return std::string {pw->pw_name};
    }
    @autoreleasepool {
      NSString *name = NSUserName();
      if (name != nil && [name length] > 0) {
        return std::string {[name UTF8String]};
      }
    }
    return {};
  }

  status_t query_status(const unlock_options_t &options) {
    const bool locked = options.is_locked_fn ? options.is_locked_fn() : is_screen_locked();
    const bool supported = probe_screen_sharing(options.port, options.probe_timeout_ms);
    return status_t {locked, supported};
  }

  std::vector<std::uint32_t> utf8_to_x11_keysyms(std::string_view text) {
    std::vector<std::uint32_t> keysyms;
    keysyms.reserve(text.size());

    std::size_t i = 0;
    while (i < text.size()) {
      const auto b0 = static_cast<std::uint8_t>(text[i]);
      std::uint32_t codepoint = 0;
      std::size_t bytes = 1;

      if ((b0 & 0x80u) == 0) {
        codepoint = b0;
      } else if ((b0 & 0xE0u) == 0xC0u && i + 1 < text.size()) {
        const auto b1 = static_cast<std::uint8_t>(text[i + 1]);
        if ((b1 & 0xC0u) == 0x80u) {
          codepoint = ((b0 & 0x1Fu) << 6) | (b1 & 0x3Fu);
          bytes = 2;
        } else {
          ++i;
          continue;
        }
      } else if ((b0 & 0xF0u) == 0xE0u && i + 2 < text.size()) {
        const auto b1 = static_cast<std::uint8_t>(text[i + 1]);
        const auto b2 = static_cast<std::uint8_t>(text[i + 2]);
        if ((b1 & 0xC0u) == 0x80u && (b2 & 0xC0u) == 0x80u) {
          codepoint = ((b0 & 0x0Fu) << 12) | ((b1 & 0x3Fu) << 6) | (b2 & 0x3Fu);
          bytes = 3;
        } else {
          ++i;
          continue;
        }
      } else if ((b0 & 0xF8u) == 0xF0u && i + 3 < text.size()) {
        const auto b1 = static_cast<std::uint8_t>(text[i + 1]);
        const auto b2 = static_cast<std::uint8_t>(text[i + 2]);
        const auto b3 = static_cast<std::uint8_t>(text[i + 3]);
        if ((b1 & 0xC0u) == 0x80u && (b2 & 0xC0u) == 0x80u && (b3 & 0xC0u) == 0x80u) {
          codepoint = ((b0 & 0x07u) << 18) | ((b1 & 0x3Fu) << 12) | ((b2 & 0x3Fu) << 6) | (b3 & 0x3Fu);
          bytes = 4;
        } else {
          ++i;
          continue;
        }
      } else {
        ++i;
        continue;
      }

      i += bytes;
      if ((codepoint >= 0x20u && codepoint <= 0x7Eu) || (codepoint >= 0xA0u && codepoint <= 0xFFu)) {
        keysyms.push_back(codepoint);
      } else if (codepoint >= 0x100u && codepoint <= 0x10FFFFu) {
        keysyms.push_back(0x01000000u | codepoint);
      }
    }

    return keysyms;
  }

  unlock_outcome_t unlock_with_rfb(
    std::string_view password,
    std::string_view username,
    const unlock_options_t &options
  ) {
    const auto query_locked = [&]() -> bool {
      return options.is_locked_fn ? options.is_locked_fn() : is_screen_locked();
    };
    const auto trigger_wake = [&]() {
      if (options.wake_display_fn) {
        options.wake_display_fn();
      } else {
        wake_display();
      }
    };

    if (password.empty()) {
      const bool locked = query_locked();
      return unlock_outcome_t {unlock_result_e::invalid_request, false, locked};
    }

    if (!query_locked()) {
      trigger_wake();
      return unlock_outcome_t {unlock_result_e::already_unlocked, true, false};
    }

    trigger_wake();

    std::string resolved_username = username.empty() ? current_username() : std::string {username};
    if (resolved_username.empty()) {
      return unlock_outcome_t {unlock_result_e::invalid_request, false, true};
    }

    scoped_fd_t fd = connect_loopback(options.port, options.io_timeout_ms);
    if (fd.get() < 0) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }

    // 1. RFB protocol version handshake
    std::array<std::uint8_t, 12> server_version {};
    if (!read_exact(fd.get(), server_version.data(), server_version.size(), options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }
    if (std::memcmp(server_version.data(), "RFB ", 4) != 0 || server_version[11] != '\n') {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }
    if (!write_all(
          fd.get(),
          reinterpret_cast<const std::uint8_t *>(RFB_CLIENT_VERSION.data()),
          RFB_CLIENT_VERSION.size(),
          options.io_timeout_ms
        )) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }

    // 2. Security type negotiation -> select Security Type 30 (Apple DH / ARD)
    std::uint8_t num_types = 0;
    if (!read_exact(fd.get(), &num_types, 1, options.io_timeout_ms) || num_types == 0) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }
    std::vector<std::uint8_t> sec_types(num_types);
    if (!read_exact(fd.get(), sec_types.data(), sec_types.size(), options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }
    if (std::find(sec_types.begin(), sec_types.end(), RFB_SECURITY_TYPE_APPLE_DH) == sec_types.end()) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }
    if (!write_all(fd.get(), &RFB_SECURITY_TYPE_APPLE_DH, 1, options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }

    // 3. Apple DH (ARD) challenge
    std::array<std::uint8_t, 4> dh_header {};
    if (!read_exact(fd.get(), dh_header.data(), dh_header.size(), options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }
    const std::uint16_t generator = read_be16(dh_header.data());
    const std::uint16_t key_length = read_be16(dh_header.data() + 2);
    if (generator < 2 || key_length < MIN_DH_KEY_LENGTH || key_length > MAX_DH_KEY_LENGTH) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }

    std::vector<std::uint8_t> prime(key_length);
    std::vector<std::uint8_t> server_pub(key_length);
    if (!read_exact(fd.get(), prime.data(), prime.size(), options.io_timeout_ms) || !read_exact(fd.get(), server_pub.data(), server_pub.size(), options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }

    std::array<std::uint8_t, ARD_BLOCK_SIZE> ciphertext {};
    std::vector<std::uint8_t> client_pub;
    if (!compute_ard_auth(generator, prime, server_pub, resolved_username, password, ciphertext, client_pub)) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }

    if (!write_all(fd.get(), ciphertext.data(), ciphertext.size(), options.io_timeout_ms) || !write_all(fd.get(), client_pub.data(), client_pub.size(), options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::screen_sharing_disabled, false, true};
    }

    // 4. SecurityResult (4-byte big-endian; 0 = OK)
    std::array<std::uint8_t, 4> sec_result_buf {};
    if (!read_exact(fd.get(), sec_result_buf.data(), sec_result_buf.size(), options.io_timeout_ms)) {
      BOOST_LOG(warning) << "macOS RFB unlock failed while reading SecurityResult";
      return unlock_outcome_t {unlock_result_e::invalid_credentials, false, true};
    }
    if (read_be32(sec_result_buf.data()) != 0) {
      BOOST_LOG(warning) << "macOS RFB unlock rejected credentials (SecurityResult != 0)";
      return unlock_outcome_t {unlock_result_e::invalid_credentials, false, true};
    }

    // 5. ClientInit (shared = 1) and ServerInit
    const std::uint8_t shared_flag = 1;
    if (!write_all(fd.get(), &shared_flag, 1, options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::still_locked, false, true};
    }
    std::array<std::uint8_t, 24> server_init_hdr {};
    if (!read_exact(fd.get(), server_init_hdr.data(), server_init_hdr.size(), options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::still_locked, false, true};
    }
    const std::uint32_t name_length = read_be32(server_init_hdr.data() + 20);
    if (name_length > MAX_SERVER_NAME_LENGTH) {
      return unlock_outcome_t {unlock_result_e::still_locked, false, true};
    }
    if (name_length > 0) {
      std::vector<std::uint8_t> server_name(name_length);
      if (!read_exact(fd.get(), server_name.data(), server_name.size(), options.io_timeout_ms)) {
        return unlock_outcome_t {unlock_result_e::still_locked, false, true};
      }
    }

    // 6. Activate RFB input, wake lock screen, clear residual password input, then type password + Return
    if (!send_minimal_framebuffer_update_request(fd.get(), options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::still_locked, false, true};
    }

    std::vector<std::uint32_t> keysyms = utf8_to_x11_keysyms(password);
    auto keysym_guard = util::fail_guard([&]() {
      if (!keysyms.empty()) {
        OPENSSL_cleanse(keysyms.data(), keysyms.size() * sizeof(std::uint32_t));
      }
    });

    if (!send_key_press(fd.get(), X11_KEYSYM_SHIFT_L, options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::still_locked, false, true};
    }
    if (options.wake_key_delay_ms > 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(options.wake_key_delay_ms));
    }
    if (!clear_lock_screen_input(fd.get(), options.io_timeout_ms, options.key_interval_ms)) {
      return unlock_outcome_t {unlock_result_e::still_locked, false, true};
    }
    if (options.clear_input_delay_ms > 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(options.clear_input_delay_ms));
    }
    for (const std::uint32_t keysym : keysyms) {
      if (!send_character_key(fd.get(), keysym, options.io_timeout_ms)) {
        return unlock_outcome_t {unlock_result_e::still_locked, false, true};
      }
      if (options.key_interval_ms > 0) {
        std::this_thread::sleep_for(std::chrono::milliseconds(options.key_interval_ms));
      }
    }
    if (!send_key_press(fd.get(), X11_KEYSYM_RETURN, options.io_timeout_ms)) {
      return unlock_outcome_t {unlock_result_e::still_locked, false, true};
    }

    // 7. Keep RFB socket open while polling lock state so screensharingd delivers all queued key events
    const auto poll_deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(std::max(0, options.poll_timeout_ms));
    const auto poll_interval = std::chrono::milliseconds(std::max(1, options.poll_interval_ms));
    while (true) {
      if (!query_locked()) {
        BOOST_LOG(info) << "macOS RFB unlock succeeded";
        return unlock_outcome_t {unlock_result_e::ok, true, false};
      }
      const auto now = std::chrono::steady_clock::now();
      if (now >= poll_deadline) {
        BOOST_LOG(warning) << "macOS RFB unlock timed out while screen remained locked";
        return unlock_outcome_t {unlock_result_e::still_locked, false, true};
      }
      const auto sleep_for = std::min(poll_interval, std::chrono::duration_cast<std::chrono::milliseconds>(poll_deadline - now));
      std::this_thread::sleep_for(sleep_for);
    }
  }

  std::string_view unlock_result_reason(unlock_result_e result) {
    switch (result) {
      case unlock_result_e::ok:
        return "ok";
      case unlock_result_e::already_unlocked:
        return "already_unlocked";
      case unlock_result_e::invalid_request:
        return "invalid_request";
      case unlock_result_e::invalid_credentials:
        return "invalid_credentials";
      case unlock_result_e::screen_sharing_disabled:
        return "screen_sharing_disabled";
      case unlock_result_e::still_locked:
        return "still_locked";
    }
    return "still_locked";
  }

#ifdef SUNSHINE_TESTS
  namespace test_support {
    void set_default_options(std::optional<unlock_options_t> options) {
      std::lock_guard lock {test_options_mutex()};
      test_options_storage() = std::move(options);
    }

    unlock_options_t active_options() {
      std::lock_guard lock {test_options_mutex()};
      if (test_options_storage()) {
        return *test_options_storage();
      }
      return {};
    }
  }  // namespace test_support
#endif
}  // namespace platf::macos::lock_screen
