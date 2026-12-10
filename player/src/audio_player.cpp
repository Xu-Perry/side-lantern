/**
 * @file player/src/audio_player.cpp
 * @brief libopus multistream decoding and bounded-latency SDL2 audio playback.
 */
#include "audio_player.h"

#include <algorithm>

namespace sidelantern::player {

  namespace {

    constexpr uint32_t kMaxAudioQueueMs = 80;
    constexpr int kMaxOpusFrameSamples = 5760;  // 120 ms at 48 kHz

  }  // namespace

  AudioPlayer::AudioPlayer() = default;

  AudioPlayer::~AudioPlayer() {
    cleanup();
  }

  int AudioPlayer::init(int audio_configuration, const OPUS_MULTISTREAM_CONFIGURATION *opus_config) {
    std::lock_guard<std::mutex> lock(mutex_);
    cleanup_locked();

    if (opus_config == nullptr || opus_config->sampleRate <= 0 || opus_config->channelCount <= 0 || opus_config->channelCount > AUDIO_CONFIGURATION_MAX_CHANNEL_COUNT) {
      return -1;
    }

    int opus_err = OPUS_OK;
    decoder_ = opus_multistream_decoder_create(
      opus_config->sampleRate,
      opus_config->channelCount,
      opus_config->streams,
      opus_config->coupledStreams,
      opus_config->mapping,
      &opus_err
    );
    if (decoder_ == nullptr || opus_err != OPUS_OK) {
      decoder_ = nullptr;
      return -2;
    }

    channels_ = opus_config->channelCount;
    samples_per_frame_ = opus_config->samplesPerFrame > 0 ? opus_config->samplesPerFrame : 240;
    pcm_buffer_.resize(static_cast<size_t>(kMaxOpusFrameSamples) * static_cast<size_t>(channels_));

    SDL_AudioSpec desired {};
    desired.freq = opus_config->sampleRate;
    desired.format = AUDIO_S16SYS;
    desired.channels = static_cast<Uint8>(channels_);
    desired.samples = static_cast<Uint16>(std::clamp(samples_per_frame_ * 2, 256, 1024));
    desired.callback = nullptr;  // Push mode via SDL_QueueAudio

    SDL_AudioSpec obtained {};
    device_id_ = SDL_OpenAudioDevice(nullptr, 0, &desired, &obtained, 0);
    if (device_id_ == 0) {
      // Allow streaming video to continue cleanly even if no audio output device is present.
      opus_multistream_decoder_destroy(decoder_);
      decoder_ = nullptr;
      return 0;
    }

    const uint64_t bytes_per_sec = static_cast<uint64_t>(opus_config->sampleRate) *
                                   static_cast<uint64_t>(channels_) *
                                   sizeof(int16_t);
    max_queued_bytes_ = static_cast<uint32_t>((bytes_per_sec * kMaxAudioQueueMs) / 1000U);
    if (max_queued_bytes_ == 0) {
      max_queued_bytes_ = 16384;
    }

    SDL_PauseAudioDevice(device_id_, 0);
    return 0;
  }

  void AudioPlayer::decode_and_play(const char *sample_data, int sample_length) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (decoder_ == nullptr || device_id_ == 0) {
      return;
    }

    const int decoded_samples = opus_multistream_decode(
      decoder_,
      reinterpret_cast<const unsigned char *>(sample_data),
      sample_length,
      pcm_buffer_.data(),
      kMaxOpusFrameSamples,
      0
    );
    if (decoded_samples <= 0) {
      return;
    }

    const uint32_t queued = SDL_GetQueuedAudioSize(device_id_);
    if (queued > max_queued_bytes_) {
      SDL_ClearQueuedAudio(device_id_);
    }

    const uint32_t byte_count = static_cast<uint32_t>(decoded_samples) *
                                static_cast<uint32_t>(channels_) *
                                static_cast<uint32_t>(sizeof(int16_t));
    SDL_QueueAudio(device_id_, pcm_buffer_.data(), byte_count);
  }

  void AudioPlayer::cleanup() {
    std::lock_guard<std::mutex> lock(mutex_);
    cleanup_locked();
  }

  void AudioPlayer::cleanup_locked() {
    if (device_id_ != 0) {
      SDL_PauseAudioDevice(device_id_, 1);
      SDL_ClearQueuedAudio(device_id_);
      SDL_CloseAudioDevice(device_id_);
      device_id_ = 0;
    }
    if (decoder_ != nullptr) {
      opus_multistream_decoder_destroy(decoder_);
      decoder_ = nullptr;
    }
    pcm_buffer_.clear();
  }

}  // namespace sidelantern::player
