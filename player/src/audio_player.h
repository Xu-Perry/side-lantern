/**
 * @file player/src/audio_player.h
 * @brief Opus multistream audio decoder and bounded-latency SDL2 audio queue player.
 */
#pragma once

#include <cstdint>
#include <Limelight.h>
#include <mutex>
#include <opus/opus_multistream.h>
#include <SDL.h>
#include <vector>

namespace sidelantern::player {

  /**
   * @brief Decodes Opus audio packets from `moonlight-common-c` and plays S16 PCM via `SDL_QueueAudio`.
   */
  class AudioPlayer {
  public:
    /**
     * @brief Construct an idle audio player.
     */
    AudioPlayer();

    /**
     * @brief Destroy the player and release Opus/SDL audio resources.
     */
    ~AudioPlayer();

    AudioPlayer(const AudioPlayer &) = delete;
    AudioPlayer &operator=(const AudioPlayer &) = delete;

    /**
     * @brief Initialize Opus multistream decoder and open the SDL playback device.
     *
     * @param audio_configuration Negotiated `AUDIO_CONFIGURATION_*` value.
     * @param opus_config Opus multistream parameters from RTSP negotiation.
     * @return `0` on success, non-zero on failure.
     */
    int init(int audio_configuration, const OPUS_MULTISTREAM_CONFIGURATION *opus_config);

    /**
     * @brief Decode one Opus packet to S16 PCM and queue it with bounded latency (~80 ms max).
     *
     * @param sample_data Pointer to compressed Opus payload (or `nullptr` for PLC).
     * @param sample_length Payload size in bytes.
     */
    void decode_and_play(const char *sample_data, int sample_length);

    /**
     * @brief Stop playback, close the SDL audio device, and destroy the Opus decoder.
     */
    void cleanup();

  private:
    /**
     * @brief Release SDL audio device and Opus decoder while `mutex_` is held.
     */
    void cleanup_locked();

    std::mutex mutex_;  ///< Serializes init/decode/cleanup calls.
    OpusMSDecoder *decoder_ = nullptr;  ///< Opus multistream decoder instance.
    SDL_AudioDeviceID device_id_ = 0;  ///< Opened SDL playback device ID.
    int channels_ = 2;  ///< Output channel count.
    int samples_per_frame_ = 240;  ///< Expected decoded samples per channel per packet.
    uint32_t max_queued_bytes_ = 0;  ///< Upper latency bound (~80 ms of PCM) before queue reset.
    std::vector<int16_t> pcm_buffer_;  ///< Reusable interleaved S16 PCM decode buffer.
  };

}  // namespace sidelantern::player
