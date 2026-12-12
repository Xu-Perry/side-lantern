/**
 * @file src/stream_congestion.h
 * @brief Bitrate-aware UDP pacing planner, adaptive FEC, and lightweight congestion control (ABR).
 */
#pragma once

// standard includes
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <optional>

namespace stream {

  /**
   * @brief Minimum intra-frame UDP pacing wire rate in bits per second (2 Mbps).
   */
  inline constexpr std::uint64_t MIN_VIDEO_PACING_BPS = 2'000'000ULL;

  /**
   * @brief Maximum intra-frame UDP pacing wire rate in bits per second (80% of 1 Gbps).
   */
  inline constexpr std::uint64_t MAX_VIDEO_PACING_BPS = 800'000'000ULL;

  /**
   * @brief Computed intra-frame UDP pacing parameters for one encoded video frame.
   */
  struct video_pacing_plan_t {
    std::uint64_t pacing_bps = MIN_VIDEO_PACING_BPS;  ///< Target wire pacing rate in bits per second.
    double packets_per_ms = 0.0;  ///< Exact packet emission rate in packets per millisecond.
    std::int64_t ns_per_packet = 1;  ///< Nanoseconds between consecutive paced packets.
    std::size_t send_batch_size = 2;  ///< Micro-batch size passed to `platf::send_batch()`.
    std::size_t pacing_group_packets = 1;  ///< Packet count between sleep/deadline pacing checks.
  };

  /**
   * @brief Compute a bitrate-aware intra-frame UDP packet pacing plan for one video frame.
   *
   * Scales UDP packet emission smoothly with the active video bitrate and FEC overhead while
   * enforcing a frame-deadline floor (65% of one frame interval) so large keyframes never build
   * inter-frame backlog. Also tightens `send_batch_size` proportionally so low-bitrate WAN/cellular
   * streams emit small smooth micro-batches instead of 64-packet bursts.
   *
   * @param effective_bitrate_kbps Active video encoder bitrate in kilobits per second.
   * @param fec_percentage Effective forward-error-correction percentage for this frame (0-100).
   * @param framerate Active stream frame rate in frames per second.
   * @param blocksize Wire block size per shard in bytes (payload + RTP header).
   * @param frame_shards_count Total data and FEC shards to transmit for this frame.
   * @return Pacing rate, per-packet interval, and micro-batch parameters for this frame.
   */
  inline video_pacing_plan_t compute_video_pacing_plan(
    int effective_bitrate_kbps,
    int fec_percentage,
    int framerate,
    std::size_t blocksize,
    std::size_t frame_shards_count
  ) {
    constexpr double PACING_HEADROOM_FACTOR = 1.45;
    constexpr double FRAME_DEADLINE_FRACTION = 0.65;

    const std::size_t safe_blocksize = std::max<std::size_t>(blocksize, 1U);
    const int safe_fec = std::clamp(fec_percentage, 0, 100);
    const int safe_fps = framerate > 0 ? framerate : 60;
    const int safe_kbps = std::max(effective_bitrate_kbps, 0);

    const double wire_bps =
      static_cast<double>(safe_kbps) * 1000.0 * static_cast<double>(100 + safe_fec) / 100.0;
    const double target_bps = std::clamp(
      wire_bps * PACING_HEADROOM_FACTOR,
      static_cast<double>(MIN_VIDEO_PACING_BPS),
      static_cast<double>(MAX_VIDEO_PACING_BPS)
    );

    double frame_deadline_bps = 0.0;
    if (frame_shards_count > 0U) {
      const double frame_bits =
        static_cast<double>(frame_shards_count) * static_cast<double>(safe_blocksize) * 8.0;
      const double frame_deadline_sec = FRAME_DEADLINE_FRACTION / static_cast<double>(safe_fps);
      frame_deadline_bps = frame_bits / frame_deadline_sec;
    }

    const double pacing_bps_double = std::clamp(
      std::max(target_bps, frame_deadline_bps),
      static_cast<double>(MIN_VIDEO_PACING_BPS),
      static_cast<double>(MAX_VIDEO_PACING_BPS)
    );
    const auto pacing_bps = static_cast<std::uint64_t>(std::llround(pacing_bps_double));
    const double bits_per_packet = static_cast<double>(safe_blocksize) * 8.0;
    const double packets_per_ms = pacing_bps_double / (bits_per_packet * 1000.0);
    const auto ns_per_packet = std::max<std::int64_t>(
      1,
      static_cast<std::int64_t>(std::llround((bits_per_packet * 1'000'000'000.0) / pacing_bps_double))
    );

    // Keep each send_batch under 64 KiB and at most 64 packets (Windows SO_SNDBUF / Linux GSO limits).
    const std::size_t max_batch = std::min<std::size_t>(
      64U,
      std::max<std::size_t>(1U, (64U * 1024U) / safe_blocksize)
    );
    const std::size_t min_batch = std::min<std::size_t>(2U, max_batch);
    const auto packets_per_ms_rounded = static_cast<std::size_t>(
      std::max<std::int64_t>(1, static_cast<std::int64_t>(std::llround(packets_per_ms)))
    );
    const std::size_t send_batch_size = std::clamp(packets_per_ms_rounded, min_batch, max_batch);
    const std::size_t pacing_group_packets = std::max<std::size_t>(
      1U,
      std::min(send_batch_size, packets_per_ms_rounded)
    );

    return video_pacing_plan_t {
      pacing_bps,
      packets_per_ms,
      ns_per_packet,
      send_batch_size,
      pacing_group_packets,
    };
  }

  /**
   * @brief Thread-safe per-session adaptive FEC and lightweight congestion (ABR) controller.
   *
   * Consumes standard Moonlight control-channel signals (`IDX_LOSS_STATS`, `IDX_REQUEST_IDR_FRAME`,
   * `IDX_INVALIDATE_REF_FRAMES`, and ENet peer RTT) alongside manual bitrate overrides to dynamically
   * adjust FEC redundancy and recommend conservative encoder bitrate backoff/recovery without ever
   * exceeding the user/client target bitrate or configured host ceiling.
   */
  class congestion_controller_t {
  public:
    using clock_t = std::chrono::steady_clock;  ///< Monotonic clock used for cooldown and clean-link windows.
    using time_point = clock_t::time_point;  ///< Timestamp type accepted by controller methods.

    /**
     * @brief Construct a congestion controller initialized to the negotiated session target bitrate.
     *
     * @param target_bitrate_kbps Negotiated video encoder target bitrate in kbps.
     * @param max_bitrate_kbps Optional host maximum bitrate ceiling in kbps (<= 0 disables clamping).
     * @param now Initial timestamp for clean-link tracking.
     */
    explicit congestion_controller_t(
      int target_bitrate_kbps,
      int max_bitrate_kbps = 0,
      time_point now = clock_t::now()
    ):
        max_bitrate_kbps_ {std::max(max_bitrate_kbps, 0)},
        target_kbps_ {clamp_target(target_bitrate_kbps, max_bitrate_kbps_)},
        current_bitrate_kbps_ {target_kbps_},
        active_encoder_bitrate_kbps_ {target_kbps_},
        last_impairment_time_ {now} {
    }

    /**
     * @brief Process a client `IDX_LOSS_STATS` report.
     *
     * @param loss_count Number of lost packets reported since the previous report.
     * @param interval_ms Elapsed milliseconds since the previous report.
     * @param now Timestamp when the report was received.
     */
    void on_loss_stats(int loss_count, int interval_ms, time_point now = clock_t::now()) {
      (void) interval_ms;
      std::lock_guard lock {mutex_};

      const int clamped_loss = std::max(loss_count, 0);
      if (clamped_loss > 0) {
        clear_expired_fec_boost_locked(now);
        last_impairment_time_ = now;
        ++consecutive_loss_windows_;
        if (clamped_loss >= 5) {
          ++consecutive_heavy_loss_windows_;
          if (consecutive_heavy_loss_windows_ >= 2) {
            sustained_loss_fec_boost_ = true;
          }
        } else {
          consecutive_heavy_loss_windows_ = 0;
        }

        if (clamped_loss >= 3 || consecutive_loss_windows_ >= 2) {
          maybe_backoff_locked(now);
        }
      } else {
        consecutive_loss_windows_ = 0;
        consecutive_heavy_loss_windows_ = 0;
        maybe_recover_locked(now);
      }
    }

    /**
     * @brief Record a client `IDX_REQUEST_IDR_FRAME` event.
     *
     * @param now Timestamp when the IDR request was received.
     */
    void on_idr_request(time_point now = clock_t::now()) {
      std::lock_guard lock {mutex_};
      clear_expired_fec_boost_locked(now);
      last_impairment_time_ = now;
    }

    /**
     * @brief Record a client `IDX_INVALIDATE_REF_FRAMES` (RFI) event.
     *
     * @param now Timestamp when the RFI request was received.
     */
    void on_rfi_request(time_point now = clock_t::now()) {
      std::lock_guard lock {mutex_};
      clear_expired_fec_boost_locked(now);
      last_impairment_time_ = now;
    }

    /**
     * @brief Record an ENet peer round-trip time sample.
     *
     * @param rtt_ms Measured ENet peer RTT in milliseconds.
     * @param now Timestamp when the RTT sample was observed.
     */
    void on_rtt_sample(int rtt_ms, time_point now = clock_t::now()) {
      if (rtt_ms <= 0) {
        return;
      }

      std::lock_guard lock {mutex_};
      if (!min_rtt_ms_ || rtt_ms < *min_rtt_ms_) {
        min_rtt_ms_ = rtt_ms;
      }
      last_rtt_ms_ = rtt_ms;

      const double min_rtt = static_cast<double>(*min_rtt_ms_);
      const double inflated_threshold = min_rtt + std::max(25.0, min_rtt * 0.6);
      if (static_cast<double>(rtt_ms) > inflated_threshold) {
        if (!rtt_inflation_start_) {
          rtt_inflation_start_ = now;
        }
        ++rtt_inflated_samples_;
        if (rtt_inflated_samples_ >= 2 && (now - *rtt_inflation_start_) >= std::chrono::seconds(1)) {
          maybe_backoff_locked(now);
        }
      } else {
        rtt_inflated_samples_ = 0;
        rtt_inflation_start_.reset();
        maybe_recover_locked(now);
      }
    }

    /**
     * @brief Reset ABR target ceiling and backoff state after a manual user bitrate update.
     *
     * @param new_target_kbps New user-requested video bitrate in kbps.
     * @param now Timestamp when the manual override took effect.
     */
    void on_user_target_bitrate_changed(int new_target_kbps, time_point now = clock_t::now()) {
      std::lock_guard lock {mutex_};
      target_kbps_ = clamp_target(new_target_kbps, max_bitrate_kbps_);
      current_bitrate_kbps_ = target_kbps_;
      active_encoder_bitrate_kbps_ = target_kbps_;
      consecutive_loss_windows_ = 0;
      consecutive_heavy_loss_windows_ = 0;
      rtt_inflated_samples_ = 0;
      rtt_inflation_start_.reset();
      last_backoff_time_.reset();
      last_recovery_time_.reset();
      sustained_loss_fec_boost_ = false;
      last_impairment_time_ = now;
    }

    /**
     * @brief Record the bitrate most recently applied by the active video encoder.
     *
     * @param applied_bitrate_kbps Bitrate in kbps actively configured on the encoder.
     */
    void on_encoder_bitrate_applied(int applied_bitrate_kbps) {
      if (applied_bitrate_kbps <= 0) {
        return;
      }
      std::lock_guard lock {mutex_};
      active_encoder_bitrate_kbps_ = applied_bitrate_kbps;
    }

    /**
     * @brief Compute the effective FEC percentage for the next video frame.
     *
     * @param base_fec Configured base FEC percentage (`config::stream.fec_percentage`).
     * @param now Current timestamp used to evaluate clean-link duration.
     * @return Effective FEC percentage in `[0, 100]`, always `0` when `base_fec <= 0`.
     */
    [[nodiscard]] int effective_fec_percentage(int base_fec, time_point now = clock_t::now()) const {
      if (base_fec <= 0) {
        return 0;
      }

      const int clamped_base = std::clamp(base_fec, 0, 100);
      const int low_fec = std::min(clamped_base, std::max(8, clamped_base / 2));
      const int boosted_fec = std::max(clamped_base, std::min(35, clamped_base + 10));

      std::lock_guard lock {mutex_};
      const auto clean_for = now >= last_impairment_time_ ? (now - last_impairment_time_) : clock_t::duration::zero();

      if (sustained_loss_fec_boost_) {
        if (clean_for < std::chrono::seconds(5)) {
          return boosted_fec;
        }
        if (clean_for < std::chrono::seconds(10)) {
          return clamped_base;
        }
        return low_fec;
      }

      if (clean_for >= std::chrono::seconds(5)) {
        return low_fec;
      }
      return clamped_base;
    }

    /**
     * @brief Return the current ABR-recommended encoder bitrate in kbps.
     *
     * Evaluates time-based recovery when the link has remained clean with normal RTT.
     *
     * @param now Current timestamp used to evaluate recovery eligibility and cooldown.
     * @return Recommended encoder bitrate in kbps, never exceeding the user target or host ceiling.
     */
    [[nodiscard]] int recommended_bitrate_kbps(time_point now = clock_t::now()) {
      std::lock_guard lock {mutex_};
      maybe_recover_locked(now);
      return current_bitrate_kbps_;
    }

    /**
     * @brief Return the active target ceiling bitrate in kbps after host clamping.
     *
     * @return Effective target bitrate ceiling in kbps.
     */
    [[nodiscard]] int target_bitrate_kbps() const {
      std::lock_guard lock {mutex_};
      return target_kbps_;
    }

    /**
     * @brief Return the bitrate currently applied to the video encoder for packet pacing.
     *
     * @return Active encoder bitrate in kbps.
     */
    [[nodiscard]] int active_encoder_bitrate_kbps() const {
      std::lock_guard lock {mutex_};
      return active_encoder_bitrate_kbps_;
    }

  private:
    void clear_expired_fec_boost_locked(time_point now) {
      if (sustained_loss_fec_boost_ && now >= last_impairment_time_ && (now - last_impairment_time_) >= std::chrono::seconds(5)) {
        sustained_loss_fec_boost_ = false;
      }
    }

    static int clamp_target(int target_kbps, int max_bitrate_kbps) {
      if (target_kbps <= 0) {
        return 0;
      }
      if (max_bitrate_kbps > 0) {
        return std::min(target_kbps, max_bitrate_kbps);
      }
      return target_kbps;
    }

    [[nodiscard]] int floor_bitrate_kbps_locked() const {
      if (target_kbps_ <= 0) {
        return 0;
      }
      const int pct_floor = static_cast<int>((static_cast<std::int64_t>(target_kbps_) * 40) / 100);
      return std::min(target_kbps_, std::max(3000, std::min(target_kbps_, pct_floor)));
    }

    [[nodiscard]] bool is_rtt_normal_locked() const {
      if (!min_rtt_ms_ || !last_rtt_ms_) {
        return true;
      }
      const double min_rtt = static_cast<double>(*min_rtt_ms_);
      const double normal_threshold = min_rtt + std::max(15.0, min_rtt * 0.3);
      return static_cast<double>(*last_rtt_ms_) <= normal_threshold;
    }

    void maybe_backoff_locked(time_point now) {
      if (target_kbps_ <= 0) {
        return;
      }
      if (last_backoff_time_ && (now - *last_backoff_time_) < std::chrono::milliseconds(1500)) {
        return;
      }

      const int floor_kbps = floor_bitrate_kbps_locked();
      const int stepped = static_cast<int>((static_cast<std::int64_t>(current_bitrate_kbps_) * 85) / 100);
      current_bitrate_kbps_ = std::max(floor_kbps, stepped);
      last_backoff_time_ = now;
      last_recovery_time_.reset();
    }

    void maybe_recover_locked(time_point now) {
      if (target_kbps_ <= 0 || current_bitrate_kbps_ >= target_kbps_) {
        return;
      }
      if (now < last_impairment_time_ || (now - last_impairment_time_) < std::chrono::seconds(6)) {
        return;
      }
      if (!is_rtt_normal_locked()) {
        return;
      }
      if (last_recovery_time_ && (now - *last_recovery_time_) < std::chrono::milliseconds(2000)) {
        return;
      }

      const int step = std::max(500, static_cast<int>((static_cast<std::int64_t>(target_kbps_) * 5) / 100));
      current_bitrate_kbps_ = std::min(target_kbps_, current_bitrate_kbps_ + step);
      last_recovery_time_ = now;
    }

    mutable std::mutex mutex_;  ///< Serializes access across control, encode, and video broadcast threads.
    int max_bitrate_kbps_ = 0;  ///< Optional host maximum bitrate ceiling in kbps.
    int target_kbps_ = 0;  ///< Effective target bitrate ceiling in kbps.
    int current_bitrate_kbps_ = 0;  ///< ABR-recommended bitrate in kbps.
    int active_encoder_bitrate_kbps_ = 0;  ///< Bitrate currently applied on the encoder in kbps.

    int consecutive_loss_windows_ = 0;  ///< Consecutive `IDX_LOSS_STATS` windows with `loss_count > 0`.
    int consecutive_heavy_loss_windows_ = 0;  ///< Consecutive `IDX_LOSS_STATS` windows with `loss_count >= 5`.
    bool sustained_loss_fec_boost_ = false;  ///< Whether sustained loss triggered elevated FEC redundancy.

    std::optional<int> min_rtt_ms_;  ///< Minimum observed ENet peer RTT in milliseconds.
    std::optional<int> last_rtt_ms_;  ///< Most recent ENet peer RTT sample in milliseconds.
    int rtt_inflated_samples_ = 0;  ///< Consecutive RTT samples exceeding the inflation threshold.
    std::optional<time_point> rtt_inflation_start_;  ///< First timestamp of the current RTT inflation streak.

    time_point last_impairment_time_;  ///< Most recent loss, IDR, or RFI timestamp.
    std::optional<time_point> last_backoff_time_;  ///< Timestamp of the most recent ABR step-down.
    std::optional<time_point> last_recovery_time_;  ///< Timestamp of the most recent ABR step-up.
  };

}  // namespace stream
