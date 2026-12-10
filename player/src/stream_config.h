/**
 * @file player/src/stream_config.h
 * @brief Conversion from IPC StartCommand into moonlight-common-c stream/server structures.
 */
#pragma once

#include "ipc.h"

#include <Limelight.h>
#include <string>

namespace sidelantern::player {

  /**
   * @brief Compute the `STREAM_CONFIGURATION.supportedVideoFormats` bitmask for the chosen codec.
   *
   * When `codec` is `"auto"`, HEVC (`VIDEO_FORMAT_H265`) is enabled alongside H.264 whenever
   * `server_codec_mode_support` advertises HEVC capability (`SCM_MASK_HEVC`); otherwise H.264 is used.
   *
   * @param codec Preferred codec name (`"h264"`, `"hevc"`, `"h265"`, `"av1"`, or `"auto"`).
   * @param server_codec_mode_support Bitmask from host `/serverinfo` `ServerCodecModeSupport`.
   * @return Bitmask of `VIDEO_FORMAT_*` flags for `moonlight-common-c`.
   */
  int select_supported_video_formats(const std::string &codec, int server_codec_mode_support);

  /**
   * @brief Populate a `moonlight-common-c` `STREAM_CONFIGURATION` from a validated `StartCommand`.
   *
   * Copies the 16-byte AES remote input key and encodes `ri_key_id` big-endian into the first
   * 4 bytes of `remoteInputAesIv`.
   *
   * @param cmd Validated start command.
   * @param config Output stream configuration struct.
   */
  void populate_stream_configuration(const StartCommand &cmd, STREAM_CONFIGURATION &config);

  /**
   * @brief Populate a `moonlight-common-c` `SERVER_INFORMATION` from a `StartCommand`.
   *
   * The string pointers inside `info` borrow memory owned by `cmd`, so `cmd` must outlive
   * the `LiStartConnection` call.
   *
   * @param cmd Validated start command whose strings remain alive.
   * @param info Output server information struct.
   */
  void populate_server_information(const StartCommand &cmd, SERVER_INFORMATION &info);

}  // namespace sidelantern::player
