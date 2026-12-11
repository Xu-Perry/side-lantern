/**
 * @file player/src/stream_config.cpp
 * @brief Builders for moonlight-common-c STREAM_CONFIGURATION and SERVER_INFORMATION.
 */
#include "stream_config.h"

#include <algorithm>
#include <cctype>
#include <cstring>

namespace sidelantern::player {

  int select_supported_video_formats(const std::string &codec, int server_codec_mode_support, bool hdr) {
    std::string normalized = codec;
    std::transform(
      normalized.begin(),
      normalized.end(),
      normalized.begin(),
      [](unsigned char ch) {
        return static_cast<char>(std::tolower(ch));
      }
    );

    if (normalized == "h264") {
      return VIDEO_FORMAT_H264;
    }
    if (normalized == "hevc" || normalized == "h265") {
      if (hdr) {
        return VIDEO_FORMAT_H265_MAIN10 | VIDEO_FORMAT_H265 | VIDEO_FORMAT_H264;
      }
      return VIDEO_FORMAT_H265;
    }
    if (normalized == "av1") {
      if (hdr) {
        return VIDEO_FORMAT_AV1_MAIN10 | VIDEO_FORMAT_AV1_MAIN8 | VIDEO_FORMAT_H265_MAIN10 | VIDEO_FORMAT_H265 | VIDEO_FORMAT_H264;
      }
      return VIDEO_FORMAT_AV1_MAIN8;
    }

    if (hdr) {
      int formats = VIDEO_FORMAT_H265_MAIN10 | VIDEO_FORMAT_H265 | VIDEO_FORMAT_H264;
      if ((server_codec_mode_support & SCM_AV1_MAIN10) != 0) {
        formats |= VIDEO_FORMAT_AV1_MAIN10;
      }
      return formats;
    }

    // "auto" SDR: prefer HEVC when advertised by host, with H.264 fallback.
    if ((server_codec_mode_support & SCM_MASK_HEVC) != 0) {
      return VIDEO_FORMAT_H265 | VIDEO_FORMAT_H264;
    }
    return VIDEO_FORMAT_H264;
  }

  void populate_stream_configuration(const StartCommand &cmd, STREAM_CONFIGURATION &config) {
    LiInitializeStreamConfiguration(&config);
    config.width = cmd.width;
    config.height = cmd.height;
    config.fps = cmd.fps;
    config.bitrate = cmd.bitrate_kbps;
    config.packetSize = cmd.packet_size > 0 ? cmd.packet_size : 1024;
    config.streamingRemotely = STREAM_CFG_AUTO;
    config.audioConfiguration = AUDIO_CONFIGURATION_STEREO;
    config.supportedVideoFormats = select_supported_video_formats(cmd.codec, cmd.server_codec_mode_support, cmd.hdr);
    config.clientRefreshRateX100 = cmd.fps * 100;
    const bool use_rec2020 = cmd.hdr && ((config.supportedVideoFormats & VIDEO_FORMAT_MASK_10BIT) != 0);
    config.colorSpace = use_rec2020 ? COLORSPACE_REC_2020 : COLORSPACE_REC_709;
    config.colorRange = COLOR_RANGE_LIMITED;
    config.encryptionFlags = ENCFLG_ALL;

    std::memcpy(config.remoteInputAesKey, cmd.ri_key.data(), sizeof(config.remoteInputAesKey));
    std::memset(config.remoteInputAesIv, 0, sizeof(config.remoteInputAesIv));
    config.remoteInputAesIv[0] = static_cast<char>((cmd.ri_key_id >> 24) & 0xFFU);
    config.remoteInputAesIv[1] = static_cast<char>((cmd.ri_key_id >> 16) & 0xFFU);
    config.remoteInputAesIv[2] = static_cast<char>((cmd.ri_key_id >> 8) & 0xFFU);
    config.remoteInputAesIv[3] = static_cast<char>(cmd.ri_key_id & 0xFFU);
  }

  void populate_server_information(const StartCommand &cmd, SERVER_INFORMATION &info) {
    LiInitializeServerInformation(&info);
    info.address = cmd.host_address.c_str();
    info.serverInfoAppVersion = cmd.app_version.c_str();
    info.serverInfoGfeVersion = cmd.gfe_version.empty() ? nullptr : cmd.gfe_version.c_str();
    info.rtspSessionUrl = cmd.rtsp_session_url.c_str();
    info.serverCodecModeSupport = cmd.server_codec_mode_support;
  }

}  // namespace sidelantern::player
