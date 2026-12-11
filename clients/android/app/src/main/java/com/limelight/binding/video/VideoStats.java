package com.limelight.binding.video;

import android.os.SystemClock;

import java.util.Locale;

class VideoStats {

    long decoderTimeMs;
    long totalTimeMs;
    int totalFrames;
    int totalFramesReceived;
    int totalFramesRendered;
    int frameLossEvents;
    int framesLost;
    char minHostProcessingLatency;
    char maxHostProcessingLatency;
    int totalHostProcessingLatency;
    int framesWithHostProcessingLatency;
    long measurementStartTimestamp;
    long totalBytesReceived;

    void recordBytesReceived(int decodeUnitLength) {
        if (decodeUnitLength > 0) {
            this.totalBytesReceived += decodeUnitLength;
        }
    }

    void add(VideoStats other) {
        this.decoderTimeMs += other.decoderTimeMs;
        this.totalTimeMs += other.totalTimeMs;
        this.totalFrames += other.totalFrames;
        this.totalFramesReceived += other.totalFramesReceived;
        this.totalFramesRendered += other.totalFramesRendered;
        this.frameLossEvents += other.frameLossEvents;
        this.framesLost += other.framesLost;
        this.totalBytesReceived += other.totalBytesReceived;

        if (this.minHostProcessingLatency == 0) {
            this.minHostProcessingLatency = other.minHostProcessingLatency;
        } else if (other.minHostProcessingLatency != 0) {
            this.minHostProcessingLatency = (char) Math.min(this.minHostProcessingLatency, other.minHostProcessingLatency);
        }
        this.maxHostProcessingLatency = (char) Math.max(this.maxHostProcessingLatency, other.maxHostProcessingLatency);
        this.totalHostProcessingLatency += other.totalHostProcessingLatency;
        this.framesWithHostProcessingLatency += other.framesWithHostProcessingLatency;

        if (this.measurementStartTimestamp == 0) {
            this.measurementStartTimestamp = other.measurementStartTimestamp;
        }

        assert other.measurementStartTimestamp == 0 || other.measurementStartTimestamp >= this.measurementStartTimestamp;
    }

    void copy(VideoStats other) {
        this.decoderTimeMs = other.decoderTimeMs;
        this.totalTimeMs = other.totalTimeMs;
        this.totalFrames = other.totalFrames;
        this.totalFramesReceived = other.totalFramesReceived;
        this.totalFramesRendered = other.totalFramesRendered;
        this.frameLossEvents = other.frameLossEvents;
        this.framesLost = other.framesLost;
        this.minHostProcessingLatency = other.minHostProcessingLatency;
        this.maxHostProcessingLatency = other.maxHostProcessingLatency;
        this.totalHostProcessingLatency = other.totalHostProcessingLatency;
        this.framesWithHostProcessingLatency = other.framesWithHostProcessingLatency;
        this.measurementStartTimestamp = other.measurementStartTimestamp;
        this.totalBytesReceived = other.totalBytesReceived;
    }

    void clear() {
        this.decoderTimeMs = 0;
        this.totalTimeMs = 0;
        this.totalFrames = 0;
        this.totalFramesReceived = 0;
        this.totalFramesRendered = 0;
        this.frameLossEvents = 0;
        this.framesLost = 0;
        this.minHostProcessingLatency = 0;
        this.maxHostProcessingLatency = 0;
        this.totalHostProcessingLatency = 0;
        this.framesWithHostProcessingLatency = 0;
        this.measurementStartTimestamp = 0;
        this.totalBytesReceived = 0;
    }

    static double computeBitrateMbps(long bytes, double elapsedSec) {
        if (bytes <= 0 || elapsedSec <= 0.0 || Double.isNaN(elapsedSec) || Double.isInfinite(elapsedSec)) {
            return 0.0;
        }
        return (bytes * 8.0) / (elapsedSec * 1_000_000.0);
    }

    static String formatBitrate(Locale locale, String template, double bitrateMbps) {
        double sanitized = (bitrateMbps > 0.0 && !Double.isNaN(bitrateMbps) && !Double.isInfinite(bitrateMbps))
                ? bitrateMbps
                : 0.0;
        return String.format(locale, template, sanitized);
    }

    static VideoStats rolloverIfDue(
            VideoStats active,
            VideoStats last,
            VideoStats global,
            long nowMs,
            long windowDurationMs,
            boolean buildSnapshot) {
        if (active.measurementStartTimestamp <= 0 || windowDurationMs <= 0 ||
                nowMs < active.measurementStartTimestamp + windowDurationMs) {
            return null;
        }

        boolean longGap = (nowMs - active.measurementStartTimestamp) >= windowDurationMs * 2;
        VideoStats snapshot = null;
        if (buildSnapshot) {
            snapshot = new VideoStats();
            if (!longGap) {
                snapshot.add(last);
            }
            snapshot.add(active);
        }

        global.add(active);
        if (longGap) {
            last.clear();
        } else {
            last.copy(active);
        }
        active.clear();
        active.measurementStartTimestamp = nowMs;
        return snapshot;
    }

    double getBitrateMbps() {
        return getBitrateMbps(SystemClock.uptimeMillis());
    }

    double getBitrateMbps(long nowMs) {
        if (this.measurementStartTimestamp <= 0 || nowMs <= this.measurementStartTimestamp) {
            return 0.0;
        }
        double elapsedSec = (nowMs - this.measurementStartTimestamp) / 1000.0;
        return computeBitrateMbps(this.totalBytesReceived, elapsedSec);
    }

    VideoStatsFps getFps() {
        return getFps(SystemClock.uptimeMillis());
    }

    VideoStatsFps getFps(long nowMs) {
        VideoStatsFps fps = new VideoStatsFps();
        if (this.measurementStartTimestamp <= 0 || nowMs <= this.measurementStartTimestamp) {
            return fps;
        }
        float elapsed = (nowMs - this.measurementStartTimestamp) / (float) 1000;
        if (elapsed > 0) {
            fps.totalFps = this.totalFrames / elapsed;
            fps.receivedFps = this.totalFramesReceived / elapsed;
            fps.renderedFps = this.totalFramesRendered / elapsed;
        }
        return fps;
    }
}

class VideoStatsFps {

    float totalFps;
    float receivedFps;
    float renderedFps;
}