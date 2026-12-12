/**
 * @file src/nvenc/nvenc_config.h
 * @brief Declarations for NVENC encoder configuration.
 */
#pragma once

// standard includes
#include <algorithm>
#include <cstdint>
#include <limits>

namespace nvenc {

  /**
   * @brief Enumerates supported nVENC two pass options.
   */
  enum class nvenc_two_pass {
    disabled,  ///< Single pass, the fastest and no extra vram
    quarter_resolution,  ///< Larger motion vectors being caught, faster and uses less extra vram
    full_resolution,  ///< Better overall statistics, slower and uses more extra vram
  };

  /**
   * @brief Enumerates supported nVENC split frame encoding options.
   */
  enum class nvenc_split_frame_encoding {
    disabled,  ///< Disable
    driver_decides,  ///< Let driver decide
    force_enabled,  ///< Force-enable
  };

  /**
   * @brief Enumerates high-level host encoding quality preset profiles.
   */
  enum class nvenc_quality_profile {
    auto_,  ///< Automatically tune NVENC from GPU capability tier and session bitrate.
    low_latency,  ///< Lowest encoding overhead (P1, quarter-res two-pass, AQ off, VBV+0).
    balanced,  ///< Balanced latency and compression quality (P3, quarter-res two-pass, AQ on, VBV+20).
    high_quality,  ///< High compression quality for capable GPUs (P5, full-res two-pass, AQ on, VBV+30).
  };

  /**
   * @brief Hardware capability summary queried from an NVENC session for automatic preset tiering.
   */
  struct nvenc_hardware_caps_t {
    int encoder_engines = 1;  ///< Number of NVENC hardware engines (`NV_ENC_CAPS_NUM_ENCODER_ENGINES`, default 1 on SDK < 13.0).
    bool supports_av1 = false;  ///< Whether the GPU supports AV1 hardware encoding.
    bool supports_multi_ref = false;  ///< Whether the GPU supports multiple reference frames (`NV_ENC_CAPS_SUPPORT_MULTIPLE_REF_FRAMES`).
  };

  /**
   * @brief NVENC encoder configuration.
   */
  struct nvenc_config {
    // High-level quality profile selected by encoding_quality_preset
    nvenc_quality_profile encoding_quality_preset = nvenc_quality_profile::auto_;  ///< High-level host encoding quality preset.

    // Quality preset from 1 to 7, higher is slower
    int quality_preset = 1;  ///< Quality preset.

    // Use optional preliminary pass for better motion vectors, bitrate distribution and stricter VBV(HRD), uses CUDA cores
    nvenc_two_pass two_pass = nvenc_two_pass::quarter_resolution;  ///< Two pass.

    // Percentage increase of VBV/HRD from the default single frame, allows low-latency variable bitrate
    int vbv_percentage_increase = 0;  ///< Vbv percentage increase.

    // Improves fades compression, uses CUDA cores
    bool weighted_prediction = false;  ///< Enable weighted prediction for NVENC.

    // Allocate more bitrate to flat regions since they're visually more perceptible, uses CUDA cores
    bool adaptive_quantization = false;  ///< Enable adaptive quantization for NVENC.

    // Don't use QP below certain value, limits peak image quality to save bitrate
    bool enable_min_qp = false;  ///< Enable minimum QP limits for NVENC.

    // Min QP value for H.264 when enable_min_qp is selected
    unsigned min_qp_h264 = 19;  ///< Min qp h264.

    // Min QP value for HEVC when enable_min_qp is selected
    unsigned min_qp_hevc = 23;  ///< Min qp HEVC.

    // Min QP value for AV1 when enable_min_qp is selected
    unsigned min_qp_av1 = 23;  ///< Min qp AV1.

    // Use CAVLC entropy coding in H.264 instead of CABAC, not relevant and here for historical reasons
    bool h264_cavlc = false;  ///< Use CAVLC entropy coding for H.264.

    // Add filler data to encoded frames to stay at target bitrate, mainly for testing
    bool insert_filler_data = false;  ///< Insert filler data to maintain bitrate constraints.

    // Enable split-frame encoding if the gpu has multiple NVENC hardware clusters
    nvenc_split_frame_encoding split_frame_encoding = nvenc_split_frame_encoding::driver_decides;  ///< Split frame encoding.

    // Explicit user overrides from sunshine.conf that take precedence over encoding_quality_preset
    bool quality_preset_explicit = false;  ///< Whether `nvenc_preset` was explicitly configured by the user.
    bool two_pass_explicit = false;  ///< Whether `nvenc_twopass` was explicitly configured by the user.
    bool adaptive_quantization_explicit = false;  ///< Whether `nvenc_spatial_aq` was explicitly configured by the user.
    bool vbv_percentage_increase_explicit = false;  ///< Whether `nvenc_vbv_increase` was explicitly configured by the user.
  };

  /**
   * @brief Resolve effective NVENC settings from the configured quality preset, GPU capabilities, and bitrate.
   *
   * Any parameter explicitly configured by the user in `sunshine.conf` always overrides the preset value;
   * non-explicit parameters inherit from the resolved preset.
   *
   * @param cfg Base NVENC configuration loaded from `sunshine.conf`.
   * @param caps Hardware capability summary queried from the NVENC driver.
   * @param effective_bitrate_kbps Effective session target bitrate in kbps after host ceiling clamping.
   * @return Effective NVENC configuration with preset defaults applied to non-explicit fields.
   */
  constexpr nvenc_config resolve_effective_nvenc_config(
    const nvenc_config &cfg,
    const nvenc_hardware_caps_t &caps,
    int effective_bitrate_kbps
  ) {
    int preset_quality = 1;
    nvenc_two_pass preset_two_pass = nvenc_two_pass::quarter_resolution;
    bool preset_aq = false;
    int preset_vbv = 0;

    switch (cfg.encoding_quality_preset) {
      case nvenc_quality_profile::low_latency:
        preset_quality = 1;
        preset_two_pass = nvenc_two_pass::quarter_resolution;
        preset_aq = false;
        preset_vbv = 0;
        break;
      case nvenc_quality_profile::balanced:
        preset_quality = 3;
        preset_two_pass = nvenc_two_pass::quarter_resolution;
        preset_aq = true;
        preset_vbv = 20;
        break;
      case nvenc_quality_profile::high_quality:
        preset_quality = 5;
        preset_two_pass = nvenc_two_pass::full_resolution;
        preset_aq = true;
        preset_vbv = 30;
        break;
      case nvenc_quality_profile::auto_:
      default:
        {
          const bool is_low_bitrate = effective_bitrate_kbps > 0 && effective_bitrate_kbps <= 35000;
          if (caps.encoder_engines >= 2 && caps.supports_av1) {
            if (is_low_bitrate) {
              preset_quality = 5;
              preset_two_pass = nvenc_two_pass::full_resolution;
              preset_aq = true;
              preset_vbv = 30;
            } else {
              preset_quality = 3;
              preset_two_pass = nvenc_two_pass::quarter_resolution;
              preset_aq = true;
              preset_vbv = 15;
            }
          } else if (caps.supports_av1 || caps.supports_multi_ref) {
            if (is_low_bitrate) {
              preset_quality = 3;
              preset_two_pass = nvenc_two_pass::quarter_resolution;
              preset_aq = true;
              preset_vbv = 20;
            } else {
              preset_quality = 2;
              preset_two_pass = nvenc_two_pass::quarter_resolution;
              preset_aq = false;
              preset_vbv = 0;
            }
          } else {
            preset_quality = 1;
            preset_two_pass = nvenc_two_pass::quarter_resolution;
            preset_aq = false;
            preset_vbv = 0;
          }
          break;
        }
    }

    nvenc_config resolved = cfg;
    if (!cfg.quality_preset_explicit) {
      resolved.quality_preset = preset_quality;
    }
    if (!cfg.two_pass_explicit) {
      resolved.two_pass = preset_two_pass;
    }
    if (!cfg.adaptive_quantization_explicit) {
      resolved.adaptive_quantization = preset_aq;
    }
    if (!cfg.vbv_percentage_increase_explicit) {
      resolved.vbv_percentage_increase = preset_vbv;
    }
    return resolved;
  }

  /**
   * @brief Computed NVENC rate-control bitrate and VBV buffer size in bits.
   */
  struct nvenc_rate_control_t {
    int effective_bitrate_kbps = 0;  ///< Requested bitrate clamped against host max_bitrate in kbps.
    std::uint32_t average_bitrate_bps = 0;  ///< Target average bitrate in bits per second.
    std::uint32_t vbv_buffer_size_bits = 0;  ///< Custom VBV buffer size in bits, or zero if unsupported.
  };

  /**
   * @brief Clamp a requested video bitrate in kbps against an optional host ceiling.
   *
   * @param requested_bitrate_kbps Requested encoder bitrate in kbps.
   * @param max_bitrate_kbps Optional host maximum bitrate in kbps (<= 0 disables clamping).
   * @return Effective encoder bitrate in kbps, clamped to a non-negative value.
   */
  constexpr int clamp_bitrate_kbps(int requested_bitrate_kbps, int max_bitrate_kbps) {
    const int clamped = max_bitrate_kbps > 0 ? (std::min) (requested_bitrate_kbps, max_bitrate_kbps) : requested_bitrate_kbps;
    return (std::max) (clamped, 0);
  }

  /**
   * @brief Compute NVENC average bitrate and VBV buffer size for initial setup or live reconfiguration.
   *
   * @param requested_bitrate_kbps Requested encoder bitrate in kbps.
   * @param max_bitrate_kbps Optional host maximum bitrate in kbps (<= 0 disables clamping).
   * @param framerate Target frame rate in frames per second.
   * @param vbv_percentage_increase Configured percentage increase over a single-frame VBV buffer.
   * @param custom_vbv_supported Whether the GPU supports custom VBV buffer sizing.
   * @return Computed rate-control values for NVENC.
   */
  constexpr nvenc_rate_control_t compute_rate_control(
    int requested_bitrate_kbps,
    int max_bitrate_kbps,
    int framerate,
    int vbv_percentage_increase,
    bool custom_vbv_supported
  ) {
    const int effective_kbps = clamp_bitrate_kbps(requested_bitrate_kbps, max_bitrate_kbps);
    const std::uint64_t bps_64 = static_cast<std::uint64_t>(effective_kbps) * 1000ULL;
    const auto avg_bps = static_cast<std::uint32_t>(
      (std::min<std::uint64_t>) (bps_64, (std::numeric_limits<std::uint32_t>::max)())
    );
    std::uint32_t vbv_bits = 0;
    if (custom_vbv_supported && framerate > 0) {
      std::uint64_t vbv_64 = static_cast<std::uint64_t>(avg_bps) / static_cast<std::uint64_t>(framerate);
      if (vbv_percentage_increase > 0) {
        vbv_64 += vbv_64 * static_cast<std::uint64_t>(vbv_percentage_increase) / 100ULL;
      }
      vbv_bits = static_cast<std::uint32_t>(
        (std::min<std::uint64_t>) (vbv_64, (std::numeric_limits<std::uint32_t>::max)())
      );
    }
    return {effective_kbps, avg_bps, vbv_bits};
  }

}  // namespace nvenc
