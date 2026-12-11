/**
 * @file player/src/audio_player.cpp
 * @brief libopus multistream decoding and bounded-latency SDL3 audio playback.
 */
#include "audio_player.h"

#include <cstdio>

namespace sidelantern::player {

  namespace {

    constexpr uint32_t kMaxAudioQueueMs = 80;
    constexpr int kMaxOpusFrameSamples = 5760;  // 120 ms at 48 kHz

  }  // namespace

  AudioPlayer::AudioPlayer() = default;

  AudioPlayer::~AudioPlayer() {
    cleanup();
  }

  int AudioPlayer::init(int /*audio_configuration*/, const OPUS_MULTISTREAM_CONFIGURATION *opus_config) {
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

    SDL_AudioSpec spec {SDL_AUDIO_S16, channels_, opus_config->sampleRate};
    stream_ = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, nullptr, nullptr);
    if (stream_ == nullptr) {
      std::fprintf(stderr, "[audio] SDL_OpenAudioDeviceStream failed (%s); continuing without audio\n", SDL_GetError());
      std::fflush(stderr);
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

    SDL_ResumeAudioStreamDevice(stream_);
    return 0;
  }

  void AudioPlayer::decode_and_play(const char *sample_data, int sample_length) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (decoder_ == nullptr || stream_ == nullptr) {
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

    const int queued = SDL_GetAudioStreamQueued(stream_);
    if (queued > 0 && static_cast<uint32_t>(queued) > max_queued_bytes_) {
      SDL_ClearAudioStream(stream_);
    }

    const int byte_count = decoded_samples * channels_ * static_cast<int>(sizeof(int16_t));
    SDL_PutAudioStreamData(stream_, pcm_buffer_.data(), byte_count);
  }

  void AudioPlayer::cleanup() {
    std::lock_guard<std::mutex> lock(mutex_);
    cleanup_locked();
  }

  void AudioPlayer::cleanup_locked() {
    if (stream_ != nullptr) {
      SDL_ClearAudioStream(stream_);
      SDL_DestroyAudioStream(stream_);
      stream_ = nullptr;
    }
    if (decoder_ != nullptr) {
      opus_multistream_decoder_destroy(decoder_);
      decoder_ = nullptr;
    }
    pcm_buffer_.clear();
  }

}  // namespace sidelantern::player
