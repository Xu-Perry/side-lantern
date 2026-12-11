/**
 * @file player/src/video_decoder.h
 * @brief FFmpeg H.264/HEVC/AV1 video decoder with hardware acceleration and software fallback.
 */
#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <Limelight.h>
#include <mutex>
#include <vector>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libavutil/imgutils.h>
#include <libswscale/swscale.h>
}

namespace sidelantern::player {

  /**
   * @brief Pixel layout of a decoded software frame ready for SDL texture upload.
   */
  enum class FramePixelFormat {
    None,  ///< No valid frame data.
    NV12,  ///< 8-bit semi-planar 4:2:0 (Y plane + interleaved UV plane).
    YUV420P,  ///< 8-bit planar 4:2:0 (separate Y, U, and V planes).
    P010,  ///< 10-bit semi-planar 4:2:0 (16-bit Y plane + interleaved 16-bit UV plane).
  };

  /**
   * @brief Self-contained decoded video frame transferred from decoder thread to main thread.
   */
  struct DecodedFrame {
    FramePixelFormat format = FramePixelFormat::None;  ///< Pixel format of planes below.
    int width = 0;  ///< Frame width in pixels.
    int height = 0;  ///< Frame height in pixels.
    int y_pitch = 0;  ///< Byte stride of Y plane.
    int uv_pitch = 0;  ///< Byte stride of UV plane (NV12/P010) or U/V planes (YUV420P).
    std::vector<uint8_t> y_plane;  ///< Y plane samples.
    std::vector<uint8_t> u_or_uv_plane;  ///< Interleaved UV plane (NV12/P010) or U plane (YUV420P).
    std::vector<uint8_t> v_plane;  ///< V plane samples (YUV420P only).
    uint64_t frame_index = 0;  ///< Monotonically increasing decoded frame sequence number.
  };

  /**
   * @brief Per-interval video decode telemetry snapshot drained once per second.
   */
  struct VideoDecodeStats {
    uint64_t received_frames = 0;  ///< Decode units submitted during the interval.
    uint64_t decoded_frames = 0;  ///< Frames decoded and published during the interval.
    uint64_t received_bytes = 0;  ///< Encoded video bytes received during the interval.
    uint64_t dropped_frames = 0;  ///< Frames dropped between sequence numbers during the interval.
    uint64_t total_dropped_frames = 0;  ///< Cumulative dropped frames across the active session.
    double host_latency_ms = -1.0;  ///< Average host capture/encode latency in ms (`< 0` if unavailable).
    double decode_latency_ms = 0.0;  ///< Average client decode + transfer latency in ms.
  };

  /**
   * @brief FFmpeg-backed decoder consuming Annex B decode units from `moonlight-common-c`.
   *
   * Attempts VideoToolbox on macOS and D3D11VA on Windows, transferring hardware surfaces to
   * NV12 (8-bit) or P010 (10-bit HDR10), and falls back automatically to software decoding if
   * hardware initialization or decoding fails.
   */
  class VideoDecoder {
  public:
    /**
     * @brief Construct an uninitialized video decoder.
     */
    VideoDecoder();

    /**
     * @brief Destroy the decoder and release all FFmpeg resources.
     */
    ~VideoDecoder();

    VideoDecoder(const VideoDecoder &) = delete;
    VideoDecoder &operator=(const VideoDecoder &) = delete;

    /**
     * @brief Register a callback invoked on the decode thread whenever a new frame is ready.
     *
     * @param callback Notification callback (typically pushes an SDL user event).
     */
    void set_frame_ready_callback(std::function<void()> callback);

    /**
     * @brief Initialize FFmpeg decoder state for the negotiated Moonlight video format.
     *
     * @param video_format Negotiated `VIDEO_FORMAT_*` code.
     * @param width Stream width in pixels.
     * @param height Stream height in pixels.
     * @param fps Stream target frames per second.
     * @return `0` on success, non-zero on failure.
     */
    int setup(int video_format, int width, int height, int fps);

    /**
     * @brief Decode one Moonlight `DECODE_UNIT` buffer chain.
     *
     * @param decode_unit Buffer list supplied by `moonlight-common-c`.
     * @return `DR_OK` on success or `DR_NEED_IDR` to request a fresh keyframe.
     */
    int submit_decode_unit(PDECODE_UNIT decode_unit);

    /**
     * @brief Release all FFmpeg contexts, frames, and conversion state.
     */
    void cleanup();

    /**
     * @brief Move the latest decoded frame into `out` if a newer frame is available.
     *
     * @param out Destination frame buffer (swapped in place to minimize allocations).
     * @return `true` if a fresh frame was returned, `false` otherwise.
     */
    bool consume_latest_frame(DecodedFrame &out);

    /**
     * @brief Atomically take and reset per-interval frame, drop, byte, and latency telemetry.
     *
     * @return Telemetry snapshot for the elapsed stats interval.
     */
    VideoDecodeStats take_stats();

    /**
     * @brief Report whether this machine and FFmpeg build support hardware decoding for `video_format`.
     *
     * @param video_format Moonlight `VIDEO_FORMAT_*` bitmask.
     * @return `true` if a hardware-accelerated decoder is available for this format.
     */
    static bool supports_hardware_decode(int video_format);

    /**
     * @brief Return the most recently decoded frame width in pixels.
     *
     * @return Frame width in pixels.
     */
    int active_width() const;

    /**
     * @brief Return the most recently decoded frame height in pixels.
     *
     * @return Frame height in pixels.
     */
    int active_height() const;

    /**
     * @brief Report whether the decoder is currently using hardware acceleration.
     *
     * @return `true` if hardware acceleration is active, `false` when using software decode.
     */
    bool using_hardware() const;

    /**
     * @brief Report whether the active video stream is 10-bit (P010 / Main10).
     *
     * @return `true` if decoding a 10-bit stream, `false` for 8-bit SDR streams.
     */
    bool is_10bit() const;

  private:
    /**
     * @brief FFmpeg `get_format` callback negotiating the active hardware pixel format.
     *
     * @param ctx Active codec context.
     * @param pix_fmts Zero-terminated list of candidate pixel formats.
     * @return Selected pixel format.
     */
    static AVPixelFormat select_hw_pixel_format(AVCodecContext *ctx, const AVPixelFormat *pix_fmts);

    /**
     * @brief Open the FFmpeg codec context with optional hardware acceleration.
     *
     * @param codec_id FFmpeg codec identifier.
     * @param allow_hw `true` to attempt platform hardware acceleration first.
     * @return `true` on success, `false` otherwise.
     */
    bool open_decoder(AVCodecID codec_id, bool allow_hw);

    /**
     * @brief Release FFmpeg codec/HW/sws contexts without clearing stats or callbacks.
     */
    void release_ffmpeg();

    /**
     * @brief Publish a decoded software AVFrame to the main-thread handoff slot.
     *
     * @param src_frame Software AVFrame (NV12, YUV420P, or convertible format).
     * @return `true` if the frame was published cleanly.
     */
    bool publish_software_frame(const AVFrame *src_frame);

    std::mutex decode_mutex_;  ///< Serializes setup/submit/cleanup calls.
    AVCodecID codec_id_ = AV_CODEC_ID_NONE;  ///< Active FFmpeg codec ID.
    AVCodecContext *codec_ctx_ = nullptr;  ///< Active FFmpeg decoder context.
    AVBufferRef *hw_device_ctx_ = nullptr;  ///< Hardware device context when HW decode is enabled.
    AVPixelFormat hw_pix_fmt_ = AV_PIX_FMT_NONE;  ///< Negotiated hardware surface pixel format.
    AVPacket *packet_ = nullptr;  ///< Reusable compressed packet wrapper.
    AVFrame *frame_ = nullptr;  ///< Reusable raw decoded frame.
    AVFrame *sw_frame_ = nullptr;  ///< Reusable software transfer frame for HW surfaces.
    AVFrame *converted_frame_ = nullptr;  ///< Reusable NV12 conversion target frame.
    SwsContext *sws_ctx_ = nullptr;  ///< Cached color/pixel-format conversion context.
    std::vector<uint8_t> packet_buffer_;  ///< Contiguous Annex B assembly buffer.
    std::atomic<bool> hw_active_ {false};  ///< `true` when hardware decode is active.
    std::atomic<bool> is_10bit_ {false};  ///< `true` when decoding a 10-bit (P010 / Main10) stream.
    bool has_decoded_hw_frame_ = false;  ///< Tracks whether HW decode has produced at least one frame.

    std::mutex frame_mutex_;  ///< Protects `latest_frame_` handoff to the main thread.
    DecodedFrame latest_frame_;  ///< Most recent decoded frame waiting for render.
    bool has_new_frame_ = false;  ///< `true` when `latest_frame_` has not yet been consumed.
    uint64_t next_frame_index_ = 1;  ///< Sequence number assigned to published frames.
    std::function<void()> on_frame_ready_;  ///< Wake callback invoked after publishing a frame.

    struct StatsAccumulator {
      uint64_t received_frames = 0;  ///< Decode units received since last stats tick.
      uint64_t received_bytes = 0;  ///< Encoded video bytes received since last stats tick.
      uint64_t decoded_frames = 0;  ///< Frames decoded since last stats tick.
      uint64_t dropped_frames = 0;  ///< Network-dropped frames detected since last stats tick.
      uint64_t total_dropped_frames = 0;  ///< Cumulative network-dropped frames in active session.
      uint64_t host_latency_sum_tenths_ms = 0;  ///< Sum of host latency samples (0.1 ms units).
      uint64_t host_latency_samples = 0;  ///< Number of host latency samples in interval.
      uint64_t decode_time_us_sum = 0;  ///< Sum of decode+transfer durations in microseconds.
      uint64_t decode_time_samples = 0;  ///< Number of decode timing samples in interval.
    };

    std::mutex stats_mutex_;  ///< Lightweight mutex keeping interval counters tear-free.
    StatsAccumulator stats_;  ///< Accumulated telemetry counters drained by `take_stats()`.
    uint32_t last_frame_number_ = 0;  ///< Most recent `DECODE_UNIT::frameNumber` observed on decode thread.
    bool has_last_frame_number_ = false;  ///< `true` once the first valid `frameNumber` has been observed.
    std::atomic<int> active_width_ {0};  ///< Most recent decoded width.
    std::atomic<int> active_height_ {0};  ///< Most recent decoded height.
  };

}  // namespace sidelantern::player
