/**
 * @file tests/unit/test_lock_screen.cpp
 * @brief Unit and mTLS endpoint tests for macOS lock-screen detection and local RFB Type 30 auto-unlock.
 */

// test includes
#include "../certificate_test_utils.h"
#include "../tests_common.h"

// standard includes
#include <array>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <future>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

// lib includes
#include <nlohmann/json.hpp>
#include <Simple-Web-Server/client_https.hpp>
#ifdef __APPLE__
  #include <arpa/inet.h>
  #include <netinet/in.h>
  #include <openssl/bn.h>
  #include <openssl/evp.h>
  #include <poll.h>
  #include <sys/socket.h>
  #include <unistd.h>
#endif

// local includes
#include <src/config.h>
#include <src/crypto.h>
#include <src/nvhttp.h>
#ifdef __APPLE__
  #include <src/platform/macos/lock_screen.h>
#endif

namespace fs = std::filesystem;

#ifdef __APPLE__
namespace {
  /** @brief Recorded RFB KeyEvent tuple from the mock server. */
  struct recorded_key_event_t {
    bool down {false};  ///< True for key-down, false for key-up.
    std::uint32_t keysym {0};  ///< X11 keysym value.

    /** @brief Compare two recorded key events for equality. */
    bool operator==(const recorded_key_event_t &) const = default;
  };

  /** @brief Local loopback mock RFB server supporting Security Type 30 (Apple DH / ARD). */
  class MockRfbType30Server {
  public:
    /** @brief Configuration controlling mock server handshake and authentication responses. */
    struct config_t {
      std::string server_version {"RFB 003.889\n"};  ///< 12-byte RFB protocol banner.
      std::vector<std::uint8_t> security_types {30};  ///< Advertised RFB security types.
      std::string expected_username {"testuser"};  ///< Username accepted by ARD auth.
      std::string expected_password {"s3cr3t!"};  ///< Password accepted by ARD auth.
      std::function<void()> on_return_key;  ///< Callback invoked when Return key-up is received.
    };

    /** @brief Bind an ephemeral loopback TCP port and start the mock server thread. */
    explicit MockRfbType30Server(config_t cfg):
        cfg_(std::move(cfg)) {
      listen_fd_ = ::socket(AF_INET, SOCK_STREAM, 0);
      if (listen_fd_ < 0) {
        return;
      }
      int reuse = 1;
      ::setsockopt(listen_fd_, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));

      sockaddr_in addr {};
      addr.sin_family = AF_INET;
      addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
      addr.sin_port = 0;
      if (::bind(listen_fd_, reinterpret_cast<const sockaddr *>(&addr), sizeof(addr)) != 0 || ::listen(listen_fd_, 4) != 0) {
        ::close(listen_fd_);
        listen_fd_ = -1;
        return;
      }

      socklen_t len = sizeof(addr);
      if (::getsockname(listen_fd_, reinterpret_cast<sockaddr *>(&addr), &len) == 0) {
        port_ = ntohs(addr.sin_port);
      }

      worker_ = std::thread([this]() {
        serve_loop();
      });
    }

    /** @brief Stop the mock server and join its background thread. */
    ~MockRfbType30Server() {
      stop();
    }

    MockRfbType30Server(const MockRfbType30Server &) = delete;
    MockRfbType30Server &operator=(const MockRfbType30Server &) = delete;

    /** @brief Return the bound loopback TCP port. */
    [[nodiscard]] std::uint16_t port() const noexcept {
      return port_;
    }

    /** @brief Close the listening socket and join the worker thread. */
    void stop() {
      stop_requested_.store(true);
      if (listen_fd_ >= 0) {
        ::shutdown(listen_fd_, SHUT_RDWR);
        ::close(listen_fd_);
        listen_fd_ = -1;
      }
      if (worker_.joinable()) {
        worker_.join();
      }
    }

    /** @brief Return the client RFB version banner received during the last connection. */
    [[nodiscard]] std::string client_version() const {
      std::lock_guard lock {mu_};
      return client_version_;
    }

    /** @brief Return the decrypted username received during the last ARD exchange. */
    [[nodiscard]] std::string received_username() const {
      std::lock_guard lock {mu_};
      return received_username_;
    }

    /** @brief Return the decrypted password received during the last ARD exchange. */
    [[nodiscard]] std::string received_password() const {
      std::lock_guard lock {mu_};
      return received_password_;
    }

    /** @brief Return the shared flag sent in ClientInit during the last connection. */
    [[nodiscard]] std::uint8_t client_init_shared() const {
      std::lock_guard lock {mu_};
      return client_init_shared_;
    }

    /** @brief Return all KeyEvent messages received during the last connection. */
    [[nodiscard]] std::vector<recorded_key_event_t> key_events() const {
      std::lock_guard lock {mu_};
      return key_events_;
    }

  private:
    static bool recv_all(int fd, std::uint8_t *buf, std::size_t size) {
      std::size_t offset = 0;
      while (offset < size) {
        const ssize_t n = ::recv(fd, buf + offset, size - offset, 0);
        if (n <= 0) {
          return false;
        }
        offset += static_cast<std::size_t>(n);
      }
      return true;
    }

    static bool send_all(int fd, const std::uint8_t *buf, std::size_t size) {
      std::size_t offset = 0;
      while (offset < size) {
        const ssize_t n = ::send(fd, buf + offset, size - offset, 0);
        if (n <= 0) {
          return false;
        }
        offset += static_cast<std::size_t>(n);
      }
      return true;
    }

    void serve_loop() {
      while (!stop_requested_.load()) {
        pollfd pfd {};
        pfd.fd = listen_fd_;
        pfd.events = POLLIN;
        const int ready = ::poll(&pfd, 1, 50);
        if (ready <= 0) {
          continue;
        }
        const int client_fd = ::accept(listen_fd_, nullptr, nullptr);
        if (client_fd < 0) {
          continue;
        }
        handle_client(client_fd);
        ::close(client_fd);
      }
    }

    void handle_client(int fd) {
      timeval tv {};
      tv.tv_sec = 2;
      ::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
      ::setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

      // 1. Protocol version
      if (!send_all(fd, reinterpret_cast<const std::uint8_t *>(cfg_.server_version.data()), cfg_.server_version.size())) {
        return;
      }
      std::array<std::uint8_t, 12> client_ver {};
      if (!recv_all(fd, client_ver.data(), client_ver.size())) {
        return;
      }
      {
        std::lock_guard lock {mu_};
        client_version_.assign(reinterpret_cast<const char *>(client_ver.data()), client_ver.size());
      }

      // 2. Security types
      std::vector<std::uint8_t> sec_msg;
      sec_msg.push_back(static_cast<std::uint8_t>(cfg_.security_types.size()));
      sec_msg.insert(sec_msg.end(), cfg_.security_types.begin(), cfg_.security_types.end());
      if (!send_all(fd, sec_msg.data(), sec_msg.size())) {
        return;
      }

      std::uint8_t chosen = 0;
      if (!recv_all(fd, &chosen, 1) || chosen != 30) {
        return;
      }

      // 3. Apple DH (ARD) challenge using a 256-bit prime for fast test execution
      constexpr std::uint16_t generator = 2;
      constexpr std::uint16_t key_len = 32;
      BN_CTX *ctx = BN_CTX_new();
      BIGNUM *p = BN_new();
      BIGNUM *g = BN_new();
      BIGNUM *priv = BN_new();
      BIGNUM *server_pub = BN_new();
      BIGNUM *client_pub_bn = nullptr;
      BIGNUM *shared_bn = BN_new();
      EVP_CIPHER_CTX *cipher_ctx = nullptr;

      auto cleanup = [&]() {
        EVP_CIPHER_CTX_free(cipher_ctx);
        BN_clear_free(shared_bn);
        BN_clear_free(client_pub_bn);
        BN_clear_free(server_pub);
        BN_clear_free(priv);
        BN_clear_free(g);
        BN_clear_free(p);
        BN_CTX_free(ctx);
      };

      // Fixed 256-bit safe-style prime (2^256 - 189)
      const char *prime_hex = "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF43";
      BN_hex2bn(&p, prime_hex);
      BN_set_word(g, generator);
      BN_rand(priv, key_len * 8 - 2, BN_RAND_TOP_ONE, BN_RAND_BOTTOM_ODD);
      BN_mod_exp(server_pub, g, priv, p, ctx);

      std::vector<std::uint8_t> prime_bytes(key_len, 0);
      std::vector<std::uint8_t> server_pub_bytes(key_len, 0);
      BN_bn2binpad(p, prime_bytes.data(), key_len);
      BN_bn2binpad(server_pub, server_pub_bytes.data(), key_len);

      std::array<std::uint8_t, 4> hdr {
        static_cast<std::uint8_t>((generator >> 8) & 0xFF),
        static_cast<std::uint8_t>(generator & 0xFF),
        static_cast<std::uint8_t>((key_len >> 8) & 0xFF),
        static_cast<std::uint8_t>(key_len & 0xFF),
      };
      if (!send_all(fd, hdr.data(), hdr.size()) || !send_all(fd, prime_bytes.data(), prime_bytes.size()) || !send_all(fd, server_pub_bytes.data(), server_pub_bytes.size())) {
        cleanup();
        return;
      }

      std::array<std::uint8_t, 128> ciphertext {};
      std::vector<std::uint8_t> client_pub_bytes(key_len, 0);
      if (!recv_all(fd, ciphertext.data(), ciphertext.size()) || !recv_all(fd, client_pub_bytes.data(), client_pub_bytes.size())) {
        cleanup();
        return;
      }

      client_pub_bn = BN_bin2bn(client_pub_bytes.data(), key_len, nullptr);
      BN_mod_exp(shared_bn, client_pub_bn, priv, p, ctx);
      std::vector<std::uint8_t> shared_bytes(key_len, 0);
      BN_bn2binpad(shared_bn, shared_bytes.data(), key_len);

      std::array<std::uint8_t, 16> aes_key {};
      unsigned int md_len = 0;
      EVP_Digest(shared_bytes.data(), shared_bytes.size(), aes_key.data(), &md_len, EVP_md5(), nullptr);

      std::array<std::uint8_t, 128> plaintext {};
      cipher_ctx = EVP_CIPHER_CTX_new();
      int out_len = 0;
      int final_len = 0;
      EVP_DecryptInit_ex(cipher_ctx, EVP_aes_128_ecb(), nullptr, aes_key.data(), nullptr);
      EVP_CIPHER_CTX_set_padding(cipher_ctx, 0);
      EVP_DecryptUpdate(cipher_ctx, plaintext.data(), &out_len, ciphertext.data(), static_cast<int>(ciphertext.size()));
      EVP_DecryptFinal_ex(cipher_ctx, plaintext.data() + out_len, &final_len);

      const char *user_ptr = reinterpret_cast<const char *>(plaintext.data());
      const char *pass_ptr = reinterpret_cast<const char *>(plaintext.data() + 64);
      const std::string got_user(user_ptr, ::strnlen(user_ptr, 64));
      const std::string got_pass(pass_ptr, ::strnlen(pass_ptr, 64));
      {
        std::lock_guard lock {mu_};
        received_username_ = got_user;
        received_password_ = got_pass;
      }

      const bool auth_ok = (got_user == cfg_.expected_username && got_pass == cfg_.expected_password);
      std::array<std::uint8_t, 4> sec_result {0, 0, 0, auth_ok ? std::uint8_t {0} : std::uint8_t {1}};
      send_all(fd, sec_result.data(), sec_result.size());
      cleanup();
      if (!auth_ok) {
        return;
      }

      // 4. ClientInit & ServerInit
      std::uint8_t shared_flag = 0;
      if (!recv_all(fd, &shared_flag, 1)) {
        return;
      }
      {
        std::lock_guard lock {mu_};
        client_init_shared_ = shared_flag;
      }

      const std::string desktop_name = "MockMac";
      std::array<std::uint8_t, 24> server_init {};
      server_init[0] = 0x07;
      server_init[1] = 0x80;  // 1920
      server_init[2] = 0x04;
      server_init[3] = 0x38;  // 1080
      server_init[23] = static_cast<std::uint8_t>(desktop_name.size());
      if (!send_all(fd, server_init.data(), server_init.size()) || !send_all(fd, reinterpret_cast<const std::uint8_t *>(desktop_name.data()), desktop_name.size())) {
        return;
      }

      // 5. Read RFB client messages until client closes socket
      std::uint8_t msg_type = 0;
      while (recv_all(fd, &msg_type, 1)) {
        if (msg_type == 3) {
          std::array<std::uint8_t, 9> fbur {};
          if (!recv_all(fd, fbur.data(), fbur.size())) {
            break;
          }
          continue;
        }
        if (msg_type == 4) {
          std::array<std::uint8_t, 7> rest {};
          if (!recv_all(fd, rest.data(), rest.size())) {
            break;
          }
          const bool down = rest[0] != 0;
          const std::uint32_t keysym =
            (static_cast<std::uint32_t>(rest[3]) << 24) |
            (static_cast<std::uint32_t>(rest[4]) << 16) |
            (static_cast<std::uint32_t>(rest[5]) << 8) |
            static_cast<std::uint32_t>(rest[6]);
          {
            std::lock_guard lock {mu_};
            key_events_.push_back(recorded_key_event_t {down, keysym});
          }
          if (!down && keysym == 0xFF0D && cfg_.on_return_key) {
            cfg_.on_return_key();
          }
          continue;
        }
        break;
      }
    }

    config_t cfg_;  ///< Mock server configuration.
    int listen_fd_ {-1};  ///< Listening socket descriptor.
    std::uint16_t port_ {0};  ///< Ephemeral loopback port.
    std::atomic<bool> stop_requested_ {false};  ///< Signals accept loop to exit.
    std::thread worker_;  ///< Background server thread.
    mutable std::mutex mu_;  ///< Protects recorded client interaction fields.
    std::string client_version_;  ///< Recorded client RFB version string.
    std::string received_username_;  ///< Recorded ARD username.
    std::string received_password_;  ///< Recorded ARD password.
    std::uint8_t client_init_shared_ {0};  ///< Recorded ClientInit shared flag.
    std::vector<recorded_key_event_t> key_events_;  ///< Recorded KeyEvent sequence.
  };

  /** @brief Allocate an ephemeral loopback port that is guaranteed to be closed. */
  std::uint16_t unused_loopback_port() {
    const int fd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
      return 0;
    }
    sockaddr_in addr {};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    std::uint16_t port = 0;
    if (::bind(fd, reinterpret_cast<const sockaddr *>(&addr), sizeof(addr)) == 0) {
      socklen_t len = sizeof(addr);
      if (::getsockname(fd, reinterpret_cast<sockaddr *>(&addr), &len) == 0) {
        port = ntohs(addr.sin_port);
      }
    }
    ::close(fd);
    return port;
  }

  /** @brief Write a string to a fixture file for TLS server/client setup. */
  void write_fixture(const fs::path &path, std::string_view contents) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    out.write(contents.data(), static_cast<std::streamsize>(contents.size()));
  }
}  // namespace

TEST(MacOsLockScreenTest, Utf8ToX11KeysymsCoversAsciiLatin1AndUnicode) {
  const auto keysyms = platf::macos::lock_screen::utf8_to_x11_keysyms("Ab! \xC3\xA9\xE4\xB8\xAD");
  const std::vector<std::uint32_t> expected {
    'A',
    'b',
    '!',
    ' ',
    0x00E9u,  // é (Latin-1)
    0x01004E2Du,  // 中 (U+4E2D -> 0x01000000 | codepoint)
  };
  EXPECT_EQ(keysyms, expected);
}

TEST(MacOsLockScreenTest, ProbeScreenSharingDetectsListeningAndRefusedLoopbackPorts) {
  MockRfbType30Server server({});
  ASSERT_GT(server.port(), 0);
  EXPECT_TRUE(platf::macos::lock_screen::probe_screen_sharing(server.port(), 300));

  const std::uint16_t closed_port = server.port();
  server.stop();
  EXPECT_FALSE(platf::macos::lock_screen::probe_screen_sharing(closed_port, 300));
}

TEST(MacOsLockScreenTest, UnlockWithRfbSucceedsAndSendsExpectedKeySequence) {
  std::atomic<bool> locked {true};
  std::atomic<int> wake_count {0};

  MockRfbType30Server::config_t server_cfg;
  server_cfg.expected_username = "alice";
  server_cfg.expected_password = "P@5";
  server_cfg.on_return_key = [&]() {
    locked.store(false);
  };
  MockRfbType30Server server(std::move(server_cfg));
  ASSERT_GT(server.port(), 0);

  platf::macos::lock_screen::unlock_options_t opts;
  opts.port = server.port();
  opts.wake_key_delay_ms = 0;
  opts.clear_input_delay_ms = 0;
  opts.key_interval_ms = 0;
  opts.poll_timeout_ms = 1000;
  opts.poll_interval_ms = 20;
  opts.is_locked_fn = [&]() {
    return locked.load();
  };
  opts.wake_display_fn = [&]() {
    wake_count.fetch_add(1);
  };

  const auto outcome = platf::macos::lock_screen::unlock_with_rfb("P@5", "alice", opts);
  EXPECT_EQ(outcome.result, platf::macos::lock_screen::unlock_result_e::ok);
  EXPECT_TRUE(outcome.unlocked);
  EXPECT_FALSE(outcome.locked);
  EXPECT_EQ(wake_count.load(), 1);
  EXPECT_EQ(server.client_version(), "RFB 003.008\n");
  EXPECT_EQ(server.received_username(), "alice");
  EXPECT_EQ(server.received_password(), "P@5");
  EXPECT_EQ(server.client_init_shared(), 1);

  const std::vector<recorded_key_event_t> expected_keys {
    {true, 0xFFE1},
    {false, 0xFFE1},
    {true, 0xFF1B},
    {false, 0xFF1B},
    {true, 0xFFEB},
    {true, 'a'},
    {false, 'a'},
    {false, 0xFFEB},
    {true, 0xFF08},
    {false, 0xFF08},
    {true, 0xFFE1},
    {true, 'P'},
    {false, 'P'},
    {false, 0xFFE1},
    {true, 0xFFE1},
    {true, '@'},
    {false, '@'},
    {false, 0xFFE1},
    {true, '5'},
    {false, '5'},
    {true, 0xFF0D},
    {false, 0xFF0D},
  };
  EXPECT_EQ(server.key_events(), expected_keys);
}

TEST(MacOsLockScreenTest, UnlockWithRfbRejectsWrongPassword) {
  MockRfbType30Server::config_t server_cfg;
  server_cfg.expected_username = "alice";
  server_cfg.expected_password = "correct";
  MockRfbType30Server server(std::move(server_cfg));
  ASSERT_GT(server.port(), 0);

  platf::macos::lock_screen::unlock_options_t opts;
  opts.port = server.port();
  opts.wake_key_delay_ms = 0;
  opts.clear_input_delay_ms = 0;
  opts.key_interval_ms = 0;
  opts.is_locked_fn = []() {
    return true;
  };
  opts.wake_display_fn = []() {
  };

  const auto outcome = platf::macos::lock_screen::unlock_with_rfb("wrong", "alice", opts);
  EXPECT_EQ(outcome.result, platf::macos::lock_screen::unlock_result_e::invalid_credentials);
  EXPECT_FALSE(outcome.unlocked);
  EXPECT_TRUE(outcome.locked);
  EXPECT_TRUE(server.key_events().empty());
}

TEST(MacOsLockScreenTest, UnlockWithRfbReportsScreenSharingDisabledWhenRefusedOrMissingType30) {
  platf::macos::lock_screen::unlock_options_t opts;
  opts.port = unused_loopback_port();
  opts.io_timeout_ms = 300;
  opts.is_locked_fn = []() {
    return true;
  };
  opts.wake_display_fn = []() {
  };

  const auto refused = platf::macos::lock_screen::unlock_with_rfb("pw", "alice", opts);
  EXPECT_EQ(refused.result, platf::macos::lock_screen::unlock_result_e::screen_sharing_disabled);
  EXPECT_FALSE(refused.unlocked);
  EXPECT_TRUE(refused.locked);

  MockRfbType30Server::config_t no_ard_cfg;
  no_ard_cfg.security_types = {2};
  MockRfbType30Server server(std::move(no_ard_cfg));
  opts.port = server.port();
  const auto unsupported = platf::macos::lock_screen::unlock_with_rfb("pw", "alice", opts);
  EXPECT_EQ(unsupported.result, platf::macos::lock_screen::unlock_result_e::screen_sharing_disabled);
}

TEST(MacOsLockScreenTest, UnlockWithRfbHandlesAlreadyUnlockedEmptyPasswordAndStillLocked) {
  std::atomic<int> wake_count {0};
  platf::macos::lock_screen::unlock_options_t opts;
  opts.port = unused_loopback_port();
  opts.is_locked_fn = []() {
    return false;
  };
  opts.wake_display_fn = [&]() {
    wake_count.fetch_add(1);
  };

  const auto already = platf::macos::lock_screen::unlock_with_rfb("pw", "alice", opts);
  EXPECT_EQ(already.result, platf::macos::lock_screen::unlock_result_e::already_unlocked);
  EXPECT_TRUE(already.unlocked);
  EXPECT_FALSE(already.locked);
  EXPECT_EQ(wake_count.load(), 1);

  const auto empty = platf::macos::lock_screen::unlock_with_rfb("", "alice", opts);
  EXPECT_EQ(empty.result, platf::macos::lock_screen::unlock_result_e::invalid_request);
  EXPECT_FALSE(empty.unlocked);
  EXPECT_FALSE(empty.locked);

  MockRfbType30Server::config_t stuck_cfg;
  stuck_cfg.expected_username = "alice";
  stuck_cfg.expected_password = "pw";
  MockRfbType30Server server(std::move(stuck_cfg));
  opts.port = server.port();
  opts.wake_key_delay_ms = 0;
  opts.clear_input_delay_ms = 0;
  opts.key_interval_ms = 0;
  opts.poll_timeout_ms = 80;
  opts.poll_interval_ms = 20;
  opts.is_locked_fn = []() {
    return true;
  };

  const auto stuck = platf::macos::lock_screen::unlock_with_rfb("pw", "alice", opts);
  EXPECT_EQ(stuck.result, platf::macos::lock_screen::unlock_result_e::still_locked);
  EXPECT_FALSE(stuck.unlocked);
  EXPECT_TRUE(stuck.locked);
}

/** @brief End-to-end mTLS HTTPS tests for `/sidelantern/v1/lock-screen` endpoints. */
class LockScreenHttpsTest: public BaseTest {
protected:
  /** @brief Isolate client auth state and reset lock-screen test options. */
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
    platf::macos::lock_screen::test_support::set_default_options(std::nullopt);
  }

  /** @brief Restore client auth state, lock-screen options, and clean up temp fixtures. */
  void TearDown() override {
    platf::macos::lock_screen::test_support::set_default_options(std::nullopt);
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

TEST_F(LockScreenHttpsTest, EndpointsEnforceAuthAndReturnContractResponses) {
  const auto server_creds = crypto::gen_creds("Sunshine lock-screen test host", 2048);
  const auto paired_creds = test_utils::certificates::generate_ca_credentials("Sunshine paired client");
  const auto unpaired_creds = test_utils::certificates::generate_ca_credentials("Sunshine unpaired client");
  ASSERT_FALSE(nvhttp::test_support::add_client("paired", paired_creds.x509, true).empty());

  const auto server_cert = fixture_dir_ / "server.pem";
  const auto server_key = fixture_dir_ / "server.key";
  const auto paired_cert = fixture_dir_ / "paired.pem";
  const auto paired_key = fixture_dir_ / "paired.key";
  const auto unpaired_cert = fixture_dir_ / "unpaired.pem";
  const auto unpaired_key = fixture_dir_ / "unpaired.key";
  write_fixture(server_cert, server_creds.x509);
  write_fixture(server_key, server_creds.pkey);
  write_fixture(paired_cert, paired_creds.x509);
  write_fixture(paired_key, paired_creds.pkey);
  write_fixture(unpaired_cert, unpaired_creds.x509);
  write_fixture(unpaired_key, unpaired_creds.pkey);

  std::shared_ptr<SimpleWeb::ScopeRunner> scope;
  auto https_server = nvhttp::test_support::make_https_server(server_cert.string(), server_key.string(), scope, true);
  https_server->config.address = "127.0.0.1";
  https_server->config.port = 0;

  std::promise<unsigned short> port_promise;
  auto port_future = port_promise.get_future();
  std::thread server_thread([&]() {
    https_server->start([&](unsigned short bound_port) {
      port_promise.set_value(bound_port);
    });
  });

  const auto bound_port = port_future.get();
  const auto target = "127.0.0.1:" + std::to_string(bound_port);
  auto stop_server = [&]() {
    https_server->stop();
    if (server_thread.joinable()) {
      server_thread.join();
    }
  };

  auto request = [&](const std::string &method, const std::string &path, const std::string &body, bool paired) {
    SimpleWeb::Client<SimpleWeb::HTTPS> client(
      target,
      false,
      paired ? paired_cert.string() : unpaired_cert.string(),
      paired ? paired_key.string() : unpaired_key.string()
    );
    SimpleWeb::CaseInsensitiveMultimap headers;
    if (!body.empty()) {
      headers.emplace("Content-Type", "application/json");
    }
    auto resp = client.request(method, path, body, headers);
    return std::pair {resp->status_code, resp->content.string()};
  };

  // Unauthenticated requests must be rejected with 401
  EXPECT_EQ(request("GET", "/sidelantern/v1/lock-screen", "", false).first, "401 Unauthorized");
  EXPECT_EQ(request("POST", "/sidelantern/v1/lock-screen/unlock", R"({"password":"x"})", false).first, "401 Unauthorized");

  // Mock RFB server + mocked lock state
  std::atomic<bool> locked {true};
  std::atomic<bool> allow_unlock {true};
  MockRfbType30Server::config_t rfb_cfg;
  rfb_cfg.expected_username = "bob";
  rfb_cfg.expected_password = "secret";
  rfb_cfg.on_return_key = [&]() {
    if (allow_unlock.load()) {
      locked.store(false);
    }
  };
  MockRfbType30Server rfb_server(std::move(rfb_cfg));
  ASSERT_GT(rfb_server.port(), 0);

  platf::macos::lock_screen::unlock_options_t opts;
  opts.port = rfb_server.port();
  opts.wake_key_delay_ms = 0;
  opts.clear_input_delay_ms = 0;
  opts.key_interval_ms = 0;
  opts.poll_timeout_ms = 120;
  opts.poll_interval_ms = 20;
  opts.is_locked_fn = [&]() {
    return locked.load();
  };
  opts.wake_display_fn = []() {
  };
  platf::macos::lock_screen::test_support::set_default_options(opts);

  // 1. GET status when locked and Screen Sharing reachable
  {
    const auto [code, body] = request("GET", "/sidelantern/v1/lock-screen", "", true);
    EXPECT_EQ(code, "200 OK");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["locked"], true);
    EXPECT_EQ(json["unlockSupported"], true);
    EXPECT_EQ(json["reason"], "ok");
    EXPECT_EQ(json["platform"], "macos");
  }

  // 2. Invalid JSON -> 400 invalid_request
  {
    const auto [code, body] = request("POST", "/sidelantern/v1/lock-screen/unlock", "{not-json", true);
    EXPECT_EQ(code, "400 Bad Request");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["unlocked"], false);
    EXPECT_EQ(json["locked"], true);
    EXPECT_EQ(json["reason"], "invalid_request");
  }

  // 3. Empty password -> 400 invalid_request
  {
    const auto [code, body] = request("POST", "/sidelantern/v1/lock-screen/unlock", R"({"password":""})", true);
    EXPECT_EQ(code, "400 Bad Request");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["unlocked"], false);
    EXPECT_EQ(json["locked"], true);
    EXPECT_EQ(json["reason"], "invalid_request");
  }

  // 4. Wrong credentials -> 401 invalid_credentials
  {
    const auto [code, body] = request("POST", "/sidelantern/v1/lock-screen/unlock", R"({"username":"bob","password":"bad"})", true);
    EXPECT_EQ(code, "401 Unauthorized");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["unlocked"], false);
    EXPECT_EQ(json["locked"], true);
    EXPECT_EQ(json["reason"], "invalid_credentials");
  }

  // 5. Still locked after valid credentials -> 409 still_locked
  allow_unlock.store(false);
  {
    const auto [code, body] = request("POST", "/sidelantern/v1/lock-screen/unlock", R"({"username":"bob","password":"secret"})", true);
    EXPECT_EQ(code, "409 Conflict");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["unlocked"], false);
    EXPECT_EQ(json["locked"], true);
    EXPECT_EQ(json["reason"], "still_locked");
  }

  // 6. Successful unlock -> 200 ok
  allow_unlock.store(true);
  {
    const auto [code, body] = request("POST", "/sidelantern/v1/lock-screen/unlock", R"({"username":"bob","password":"secret"})", true);
    EXPECT_EQ(code, "200 OK");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["unlocked"], true);
    EXPECT_EQ(json["locked"], false);
    EXPECT_EQ(json["reason"], "ok");
  }

  // 7. Already unlocked -> 200 already_unlocked
  {
    const auto [code, body] = request("POST", "/sidelantern/v1/lock-screen/unlock", R"({"username":"bob","password":"secret"})", true);
    EXPECT_EQ(code, "200 OK");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["unlocked"], true);
    EXPECT_EQ(json["locked"], false);
    EXPECT_EQ(json["reason"], "already_unlocked");
  }

  // 8. Screen Sharing disabled -> GET reports unlockSupported=false, POST returns 503
  locked.store(true);
  rfb_server.stop();
  {
    const auto [code, body] = request("GET", "/sidelantern/v1/lock-screen", "", true);
    EXPECT_EQ(code, "200 OK");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["locked"], true);
    EXPECT_EQ(json["unlockSupported"], false);
    EXPECT_EQ(json["reason"], "screen_sharing_disabled");
    EXPECT_EQ(json["platform"], "macos");
  }
  {
    const auto [code, body] = request("POST", "/sidelantern/v1/lock-screen/unlock", R"({"username":"bob","password":"secret"})", true);
    EXPECT_EQ(code, "503 Service Unavailable");
    const auto json = nlohmann::json::parse(body);
    EXPECT_EQ(json["unlocked"], false);
    EXPECT_EQ(json["locked"], true);
    EXPECT_EQ(json["reason"], "screen_sharing_disabled");
  }

  stop_server();
}
#endif
