/**
 * @file tests/unit/test_nvenc_utils.cpp
 * @brief Tests for NVENC SDK 13.1 format conversion and native handle forwarding.
 */

#ifdef _WIN32
  // test includes
  #include "../tests_common.h"

  // standard includes
  #include <array>
  #include <bit>
  #include <cstdint>
  #include <cstring>
  #include <limits>
  #include <tuple>
  #include <utility>

  // local includes
  #include "src/config.h"
  #include "src/nvenc/nvenc_base.h"
  #include "src/nvenc/nvenc_d3d11.h"
  #include "src/nvenc/nvenc_utils.h"
  #include "src/utility.h"

namespace {
  using namespace nvenc_1301;

  /**
   * @brief Driver observations used to verify opaque encoder-session cleanup.
   */
  struct driver_state_t {
    NVENCSTATUS open_status = NV_ENC_SUCCESS;  ///< Status returned by the fake session-open callback.
    std::uintptr_t opened_device = 0;  ///< Address of the native device forwarded to NVENC.
    int opens = 0;  ///< Session-open calls observed by the driver.
    int destructions = 0;  ///< Session-destroy calls observed by the driver.
    GUID selected_preset {};  ///< Preset GUID forwarded to the driver.
    int preset_queries = 0;  ///< Preset configuration calls observed by the driver.
  };

  driver_state_t driver;  ///< Fake driver state and opaque session identity.

  /**
   * @brief Return an opaque session and record the underlying native device.
   * @param params NVENC parameters supplied by the base encoder.
   * @param encoder Receives the fake driver's opaque session identity.
   * @return Configured session-open status.
   */
  NVENCSTATUS NVENCAPI open_session(NV_ENC_OPEN_ENCODE_SESSION_EX_PARAMS *params, void **encoder) {  // NOSONAR(cpp:S5008): NVENC's session-open callback requires a void double pointer for its opaque encoder handle.
    driver.opened_device = std::bit_cast<std::uintptr_t>(params->device);
    ++driver.opens;
    *encoder = &driver;
    return driver.open_status;
  }

  /**
   * @brief Stop initialization after the session has been opened.
   * @param encoder Opaque session supplied by NVENC.
   * @param count Receives the number of supported codec GUIDs.
   * @return An error that forces the base encoder to release the session.
   */
  NVENCSTATUS NVENCAPI fail_guid_count(void *encoder, std::uint32_t *count) {  // NOSONAR(cpp:S5008): NVENC's GUID-count callback requires a void pointer for its opaque encoder handle.
    EXPECT_EQ(encoder, &driver);
    *count = 0;
    return NV_ENC_ERR_GENERIC;
  }

  /**
   * @brief Verify and release the opaque session returned by the fake driver.
   * @param encoder Opaque session identity being destroyed.
   * @return Success after recording the destruction.
   */
  NVENCSTATUS NVENCAPI destroy_session(void *encoder) {  // NOSONAR(cpp:S5008): NVENC's session-destroy callback requires a void pointer for its opaque encoder handle.
    EXPECT_EQ(encoder, &driver);
    ++driver.destructions;
    return NV_ENC_SUCCESS;
  }

  /**
   * @brief Base encoder with a fake driver and a typed D3D11 or CUDA device.
   */
  class fake_session_encoder_t: public nvenc_base {
  public:
    /**
     * @brief Install fake driver callbacks for one native device type.
     * @param cuda Whether the test uses a CUDA context instead of a D3D11 device.
     * @param observe_preset Whether the driver should continue through preset selection.
     * @note Unused session parameter types are inferred from the SDK callback signatures.
     */
    explicit fake_session_encoder_t(bool cuda, bool observe_preset = false):
        nvenc_base(cuda ? NV_ENC_DEVICE_TYPE_CUDA : NV_ENC_DEVICE_TYPE_DIRECTX) {
      nvenc = std::make_shared<NV_ENCODE_API_FUNCTION_LIST>();
      nvenc->nvEncOpenEncodeSessionEx = &open_session;
      nvenc->nvEncGetEncodeGUIDCount = &fail_guid_count;
      nvenc->nvEncDestroyEncoder = &destroy_session;
      if (observe_preset) {
        nvenc->nvEncGetEncodeGUIDCount = [](auto *, std::uint32_t *count) {
          *count = 1;
          return NV_ENC_SUCCESS;
        };
        nvenc->nvEncGetEncodeGUIDs = [](auto *, GUID *guids, std::uint32_t, std::uint32_t *count) {
          *guids = NV_ENC_CODEC_H264_GUID;
          *count = 1;
          return NV_ENC_SUCCESS;
        };
        nvenc->nvEncGetEncodeCaps = [](auto *, GUID, NV_ENC_CAPS_PARAM *params, int *value) {
          *value = params->capsToQuery == NV_ENC_CAPS_WIDTH_MAX || params->capsToQuery == NV_ENC_CAPS_HEIGHT_MAX ? 4096 : 0;
          return NV_ENC_SUCCESS;
        };
        nvenc->nvEncGetEncodePresetConfigEx = [](auto *, GUID, GUID preset, NV_ENC_TUNING_INFO, NV_ENC_PRESET_CONFIG *) {
          driver.selected_preset = preset;
          ++driver.preset_queries;
          return NV_ENC_ERR_GENERIC;
        };
      }
      constexpr std::uintptr_t device_address = 0x1234;
      if (cuda) {
        device = std::bit_cast<CUcontext>(device_address);
      } else {
        device = std::bit_cast<ID3D11Device *>(device_address);
      }
    }

  protected:
    bool init_library() override {
      return false;
    }

    bool create_and_register_input_buffer() override {
      ADD_FAILURE() << "Initialization should stop before registering an input buffer";
      return false;
    }
  };

  /**
   * @brief Device type and session-open status exercised by the fake driver.
   */
  struct NvencNativeHandleTest: testing::TestWithParam<std::tuple<bool, NVENCSTATUS>> {};

  /**
   * @brief Native encoder exposing its typed completion event for lifetime checks.
   */
  class completion_event_encoder_t: public nvenc_d3d11 {
  public:
    completion_event_encoder_t():
        nvenc_d3d11(NV_ENC_DEVICE_TYPE_DIRECTX, {}) {
    }

    ID3D11Texture2D *get_input_texture() override {
      return nullptr;
    }

    /**
     * @brief Borrow the event registered for asynchronous encoding.
     * @return Native completion event owned by this encoder.
     */
    completion_event_t *completion_event() const {
      return async_event_handle;
    }

  protected:
    bool create_and_register_input_buffer() override {
      return false;
    }
  };
}  // namespace

/**
 * @brief Preset selection forwards every supported GUID and both boundary fallbacks to the driver.
 */
TEST(NvencPresetTest, PreservesGuidMappingsAndBoundaryFallbacks) {
  using namespace nvenc_1301;
  const std::array cases {
    std::pair {0, NV_ENC_PRESET_P1_GUID},
    std::pair {1, NV_ENC_PRESET_P1_GUID},
    std::pair {2, NV_ENC_PRESET_P2_GUID},
    std::pair {3, NV_ENC_PRESET_P3_GUID},
    std::pair {4, NV_ENC_PRESET_P4_GUID},
    std::pair {5, NV_ENC_PRESET_P5_GUID},
    std::pair {6, NV_ENC_PRESET_P6_GUID},
    std::pair {7, NV_ENC_PRESET_P7_GUID},
    std::pair {8, NV_ENC_PRESET_P7_GUID},
    std::pair {-1, NV_ENC_PRESET_P7_GUID},
    std::pair {std::numeric_limits<int>::max(), NV_ENC_PRESET_P7_GUID},
  };
  for (const auto &[number, expected] : cases) {
    driver = {};
    fake_session_encoder_t encoder {false, true};
    nvenc::nvenc_config config {};
    config.quality_preset = number;
    config.quality_preset_explicit = true;
    video::config_t client_config {};
    client_config.width = 64;
    client_config.height = 64;
    const auto colorspace = video::colorspace_from_client_config(client_config, false);
    EXPECT_FALSE(encoder.create_encoder(config, client_config, colorspace, platf::pix_fmt_e::nv12));
    EXPECT_EQ(driver.preset_queries, 1);
    EXPECT_EQ(std::memcmp(&driver.selected_preset, &expected, sizeof(GUID)), 0) << number;
    EXPECT_EQ(driver.destructions, 1);
  }
}

TEST(NvencCompletionEventTest, TypedEventCanBeSignaledAndIsClosedWithTheEncoder) {
  nvenc_1301::completion_event_t *event = nullptr;
  {
    completion_event_encoder_t encoder;
    event = encoder.completion_event();
    ASSERT_NE(event, nullptr);
    EXPECT_EQ(WaitForSingleObject(event, 0), WAIT_TIMEOUT);
    ASSERT_TRUE(SetEvent(event));
    EXPECT_EQ(WaitForSingleObject(event, 0), WAIT_OBJECT_0);
  }
  EXPECT_EQ(WaitForSingleObject(event, 0), WAIT_FAILED);
  EXPECT_EQ(GetLastError(), ERROR_INVALID_HANDLE);
}

TEST_P(NvencNativeHandleTest, PreservesNativeDeviceAndReleasesReturnedSessionOnFailure) {
  const auto &[cuda, status] = GetParam();
  driver = {};
  driver.open_status = status;
  fake_session_encoder_t encoder {cuda};
  video::config_t client_config {};
  client_config.width = 64;
  client_config.height = 64;
  const auto colorspace = video::colorspace_from_client_config(client_config, false);
  EXPECT_FALSE(encoder.create_encoder({}, client_config, colorspace, platf::pix_fmt_e::nv12));
  EXPECT_EQ(driver.opened_device, 0x1234U);
  EXPECT_EQ(driver.opens, 1);
  EXPECT_EQ(driver.destructions, 1);
}

INSTANTIATE_TEST_SUITE_P(
  DeviceTypesAndOpenStatuses,
  NvencNativeHandleTest,
  testing::Combine(testing::Bool(), testing::Values(NV_ENC_SUCCESS, NV_ENC_ERR_GENERIC))
);

TEST(NvencFormatMappingTest, MapsSupportedFormatsAndRejectsUnsupportedOnes) {
  using enum platf::pix_fmt_e;
  using enum nvenc_1301::NV_ENC_BUFFER_FORMAT;
  const std::array cases {
    std::pair {nv12, NV_ENC_BUFFER_FORMAT_NV12},
    std::pair {p010, NV_ENC_BUFFER_FORMAT_YUV420_10BIT},
    std::pair {ayuv, NV_ENC_BUFFER_FORMAT_AYUV},
    std::pair {yuv444p, NV_ENC_BUFFER_FORMAT_YUV444},
    std::pair {yuv444p16, NV_ENC_BUFFER_FORMAT_YUV444_10BIT},
    std::pair {unknown, NV_ENC_BUFFER_FORMAT_UNDEFINED},
    std::pair {y410, NV_ENC_BUFFER_FORMAT_UNDEFINED},
    std::pair {yuv420p, NV_ENC_BUFFER_FORMAT_UNDEFINED},
    std::pair {yuv420p10, NV_ENC_BUFFER_FORMAT_UNDEFINED},
  };
  for (const auto &[format, expected] : cases) {
    EXPECT_EQ(nvenc_1301::nvenc_format_from_sunshine_format(format), expected) << std::to_underlying(format);
  }
}

namespace {
  /**
   * @brief Driver observations for NVENC rate-control initialization and in-place bitrate reconfiguration.
   */
  struct reconfigure_driver_state_t {
    int encoder_engines = 1;  ///< Simulated NV_ENC_CAPS_NUM_ENCODER_ENGINES capability value.
    bool supports_av1 = false;  ///< Whether NV_ENC_CODEC_AV1_GUID is advertised in encode GUIDs.
    bool supports_multi_ref = false;  ///< Simulated NV_ENC_CAPS_SUPPORT_MULTIPLE_REF_FRAMES value.
    GUID init_preset = {};  ///< Preset GUID passed to NvEncInitializeEncoder().
    NV_ENC_MULTI_PASS init_multipass = NV_ENC_MULTI_PASS_DISABLED;  ///< Multi-pass mode passed to NvEncInitializeEncoder().
    std::uint32_t init_enable_aq = 0;  ///< Spatial AQ flag passed to NvEncInitializeEncoder().
    std::uint32_t init_avg_bitrate = 0;  ///< Average bitrate passed to NvEncInitializeEncoder().
    std::uint32_t init_vbv_size = 0;  ///< VBV buffer size passed to NvEncInitializeEncoder().
    std::uint32_t reconfig_avg_bitrate = 0;  ///< Average bitrate passed to the last NvEncReconfigureEncoder().
    std::uint32_t reconfig_vbv_size = 0;  ///< VBV buffer size passed to the last NvEncReconfigureEncoder().
    std::uint32_t last_force_idr = 0;  ///< forceIDR flag passed to the last NvEncReconfigureEncoder().
    std::uint32_t last_reset_encoder = 0;  ///< resetEncoder flag passed to the last NvEncReconfigureEncoder().
    int reconfig_calls = 0;  ///< Number of NvEncReconfigureEncoder() invocations.
    NVENCSTATUS first_reconfig_status = NV_ENC_SUCCESS;  ///< Status returned by the first reconfigure attempt.
    NVENCSTATUS retry_reconfig_status = NV_ENC_SUCCESS;  ///< Status returned by subsequent reconfigure attempts.
    int dummy_bitstream = 0;  ///< Synthetic output bitstream handle.
    int dummy_input = 0;  ///< Synthetic registered input resource handle.
  };

  reconfigure_driver_state_t reconfig_driver;  ///< Fake driver state for bitrate reconfiguration tests.

  /**
   * @brief Base encoder with a full fake NVENC driver supporting initialize and reconfigure callbacks.
   */
  class fake_reconfigure_encoder_t final: public nvenc_1301::nvenc_base {
  public:
    fake_reconfigure_encoder_t():
        nvenc_base(NV_ENC_DEVICE_TYPE_DIRECTX) {
      nvenc = std::make_shared<NV_ENCODE_API_FUNCTION_LIST>();
      nvenc->nvEncOpenEncodeSessionEx = [](NV_ENC_OPEN_ENCODE_SESSION_EX_PARAMS *, void **enc) {
        *enc = &reconfig_driver;
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncGetEncodeGUIDCount = [](void *, std::uint32_t *count) {
        *count = reconfig_driver.supports_av1 ? 2U : 1U;
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncGetEncodeGUIDs = [](void *, GUID *guids, std::uint32_t guid_size, std::uint32_t *count) {
        std::uint32_t written = 0;
        if (guid_size > written) {
          guids[written++] = NV_ENC_CODEC_H264_GUID;
        }
        if (reconfig_driver.supports_av1 && guid_size > written) {
          guids[written++] = NV_ENC_CODEC_AV1_GUID;
        }
        *count = written;
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncGetEncodeCaps = [](void *, GUID, NV_ENC_CAPS_PARAM *params, int *value) {
        if (params->capsToQuery == NV_ENC_CAPS_WIDTH_MAX || params->capsToQuery == NV_ENC_CAPS_HEIGHT_MAX) {
          *value = 4096;
        } else if (params->capsToQuery == NV_ENC_CAPS_SUPPORT_CUSTOM_VBV_BUF_SIZE) {
          *value = 1;
        } else if (params->capsToQuery == NV_ENC_CAPS_NUM_ENCODER_ENGINES) {
          *value = reconfig_driver.encoder_engines;
        } else if (params->capsToQuery == NV_ENC_CAPS_SUPPORT_MULTIPLE_REF_FRAMES) {
          *value = reconfig_driver.supports_multi_ref ? 1 : 0;
        } else {
          *value = 0;
        }
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncGetEncodePresetConfigEx = [](void *, GUID, GUID, NV_ENC_TUNING_INFO, NV_ENC_PRESET_CONFIG *preset_cfg) {
        preset_cfg->presetCfg = {.version = NV_ENC_CONFIG_VER};
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncInitializeEncoder = [](void *, NV_ENC_INITIALIZE_PARAMS *params) {
        reconfig_driver.init_preset = params->presetGUID;
        reconfig_driver.init_multipass = params->encodeConfig->rcParams.multiPass;
        reconfig_driver.init_enable_aq = params->encodeConfig->rcParams.enableAQ;
        reconfig_driver.init_avg_bitrate = params->encodeConfig->rcParams.averageBitRate;
        reconfig_driver.init_vbv_size = params->encodeConfig->rcParams.vbvBufferSize;
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncCreateBitstreamBuffer = [](void *, NV_ENC_CREATE_BITSTREAM_BUFFER *params) {
        params->bitstreamBuffer = &reconfig_driver.dummy_bitstream;
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncDestroyBitstreamBuffer = [](void *, NV_ENC_OUTPUT_PTR) {
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncUnregisterResource = [](void *, NV_ENC_REGISTERED_PTR) {
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncDestroyEncoder = [](void *) {
        return NV_ENC_SUCCESS;
      };
      nvenc->nvEncReconfigureEncoder = [](void *, NV_ENC_RECONFIGURE_PARAMS *params) {
        ++reconfig_driver.reconfig_calls;
        reconfig_driver.reconfig_avg_bitrate = params->reInitEncodeParams.encodeConfig->rcParams.averageBitRate;
        reconfig_driver.reconfig_vbv_size = params->reInitEncodeParams.encodeConfig->rcParams.vbvBufferSize;
        reconfig_driver.last_force_idr = params->forceIDR;
        reconfig_driver.last_reset_encoder = params->resetEncoder;
        return reconfig_driver.reconfig_calls == 1 ? reconfig_driver.first_reconfig_status : reconfig_driver.retry_reconfig_status;
      };
      constexpr std::uintptr_t device_address = 0x1234;
      device = std::bit_cast<ID3D11Device *>(device_address);
    }

    ~fake_reconfigure_encoder_t() override {
      if (encoder) {
        destroy_encoder();
      }
    }

  protected:
    bool init_library() override {
      return false;
    }

    bool create_and_register_input_buffer() override {
      registered_input_buffer = &reconfig_driver.dummy_input;
      return true;
    }
  };
}  // namespace

TEST(NvencBitrateReconfigureTest, ClampsInitialAndReconfiguredBitrateAndRetriesOnInvalidParam) {
  using namespace nvenc_1301;
  const int saved_max_bitrate = config::video.max_bitrate;
  auto restore_max_bitrate = util::fail_guard([&] {
    config::video.max_bitrate = saved_max_bitrate;
  });

  reconfig_driver = {};
  config::video.max_bitrate = 30000;

  fake_reconfigure_encoder_t encoder;
  nvenc::nvenc_config nv_config {};
  nv_config.vbv_percentage_increase = 0;

  video::config_t client_config {};
  client_config.width = 1920;
  client_config.height = 1080;
  client_config.framerate = 60;
  client_config.bitrate = 80000;
  client_config.videoFormat = 0;
  const auto colorspace = video::colorspace_from_client_config(client_config, false);

  ASSERT_TRUE(encoder.create_encoder(nv_config, client_config, colorspace, platf::pix_fmt_e::nv12));
  EXPECT_EQ(reconfig_driver.init_avg_bitrate, 30000000U);
  EXPECT_EQ(reconfig_driver.init_vbv_size, 500000U);

  EXPECT_TRUE(encoder.reconfigure_bitrate(15000, false));
  EXPECT_EQ(reconfig_driver.reconfig_calls, 1);
  EXPECT_EQ(reconfig_driver.reconfig_avg_bitrate, 15000000U);
  EXPECT_EQ(reconfig_driver.reconfig_vbv_size, 250000U);
  EXPECT_EQ(reconfig_driver.last_force_idr, 0U);
  EXPECT_EQ(reconfig_driver.last_reset_encoder, 0U);

  reconfig_driver.reconfig_calls = 0;
  EXPECT_TRUE(encoder.reconfigure_bitrate(18000, true));
  EXPECT_EQ(reconfig_driver.reconfig_calls, 1);
  EXPECT_EQ(reconfig_driver.reconfig_avg_bitrate, 18000000U);
  EXPECT_EQ(reconfig_driver.reconfig_vbv_size, 300000U);
  EXPECT_EQ(reconfig_driver.last_force_idr, 1U);
  EXPECT_EQ(reconfig_driver.last_reset_encoder, 0U);

  reconfig_driver.reconfig_calls = 0;
  reconfig_driver.first_reconfig_status = NV_ENC_ERR_INVALID_PARAM;
  reconfig_driver.retry_reconfig_status = NV_ENC_SUCCESS;
  EXPECT_TRUE(encoder.reconfigure_bitrate(45000, false));
  EXPECT_EQ(reconfig_driver.reconfig_calls, 2);
  EXPECT_EQ(reconfig_driver.reconfig_avg_bitrate, 30000000U);
  EXPECT_EQ(reconfig_driver.reconfig_vbv_size, 500000U);
  EXPECT_EQ(reconfig_driver.last_force_idr, 1U);
  EXPECT_EQ(reconfig_driver.last_reset_encoder, 1U);

  reconfig_driver.reconfig_calls = 0;
  reconfig_driver.first_reconfig_status = NV_ENC_ERR_GENERIC;
  EXPECT_FALSE(encoder.reconfigure_bitrate(12000, false));
  EXPECT_EQ(reconfig_driver.reconfig_calls, 1);
}

/**
 * @brief Verify `auto_` tiering resolves high-tier GPU preset settings and preserves resolved VBV on live reconfigure.
 */
TEST(NvencBitrateReconfigureTest, AutoPresetResolvesHardwareTierAndPreservesResolvedVbvOnReconfigure) {
  using namespace nvenc_1301;
  const int saved_max_bitrate = config::video.max_bitrate;
  auto restore_max_bitrate = util::fail_guard([&] {
    config::video.max_bitrate = saved_max_bitrate;
  });

  reconfig_driver = {};
  reconfig_driver.encoder_engines = 2;
  reconfig_driver.supports_av1 = true;
  reconfig_driver.supports_multi_ref = true;
  config::video.max_bitrate = 0;

  fake_reconfigure_encoder_t encoder;
  nvenc::nvenc_config nv_config {};
  nv_config.encoding_quality_preset = nvenc::nvenc_quality_profile::auto_;

  video::config_t client_config {};
  client_config.width = 1920;
  client_config.height = 1080;
  client_config.framerate = 60;
  client_config.bitrate = 20000;
  client_config.videoFormat = 0;
  const auto colorspace = video::colorspace_from_client_config(client_config, false);

  ASSERT_TRUE(encoder.create_encoder(nv_config, client_config, colorspace, platf::pix_fmt_e::nv12));
  EXPECT_EQ(std::memcmp(&reconfig_driver.init_preset, &NV_ENC_PRESET_P5_GUID, sizeof(GUID)), 0);
  EXPECT_EQ(reconfig_driver.init_multipass, NV_ENC_TWO_PASS_FULL_RESOLUTION);
  EXPECT_EQ(reconfig_driver.init_enable_aq, 1U);
  EXPECT_EQ(reconfig_driver.init_avg_bitrate, 20000000U);
  // 20_000_000 / 60 = 333_333; +30% VBV => 433_332
  EXPECT_EQ(reconfig_driver.init_vbv_size, 433332U);

  // Smooth ABR reconfigure keeps the resolved +30% VBV boost without forcing an IDR frame.
  EXPECT_TRUE(encoder.reconfigure_bitrate(15000, false));
  EXPECT_EQ(reconfig_driver.reconfig_avg_bitrate, 15000000U);
  // 15_000_000 / 60 = 250_000; +30% VBV => 325_000
  EXPECT_EQ(reconfig_driver.reconfig_vbv_size, 325000U);
  EXPECT_EQ(reconfig_driver.last_force_idr, 0U);
  EXPECT_EQ(reconfig_driver.last_reset_encoder, 0U);
}
#endif
