// Cinemakom (docs/PLAYER_PERF.md V2): which display refresh each video frame
// is shown on, for the video layer (video_layer.cc). Plain C++, no GTK, EGL or
// Wayland, so test/frame_schedule_test.cc can check it against simulated
// clocks. All times are nanoseconds on one clock (CLOCK_MONOTONIC in the app).
//
// A 23.976 fps video on a 60 Hz display must stay 2 or 3 refreshes per frame,
// in turn; a frame held 4 and the next 1 is the hitch the owner sees.
// Showing each frame on the refresh nearest its target time gives exactly
// that cadence (the gaps are always the floor or the ceiling of the frame's
// length in refreshes), unless the targets jitter across the midpoint between
// two refreshes. mpv's targets come from the audio clock and jitter a little,
// and a frame rate near a multiple of the refresh rate (30 fps at 60 Hz)
// keeps frames near the same midpoint for many frames in a row. So:
//
// 1. The targets are smoothed by an alpha-beta filter, which follows the
//    frame rate (and its drift against the display) but not the jitter.
// 2. The smoothed target goes to its nearest refresh, except within
//    `hysteresis` of a refresh of the midpoint, where the frame keeps the
//    side the last frame was on.
// 3. A frame is never shown before it can be (the commit deadline).
// 4. If frames keep arriving too late for their refresh (mpv on PulseAudio
//    hands them over later and less evenly than on PipeWire), every frame is
//    shown a refresh later (`delay`), so the lateness becomes a steady
//    offset instead of some frames being pushed to the next refresh (a hitch
//    each time). The delay goes back down once frames would fit without it.

#ifndef FRAME_SCHEDULE_H_
#define FRAME_SCHEDULE_H_

#include <algorithm>
#include <cstdint>
#include <cstdlib>

namespace frame_schedule {

// Floor division for a positive divisor.
inline int64_t floor_div(int64_t a, int64_t b) {
  int64_t q = a / b;
  return (a % b != 0 && a < 0) ? q - 1 : q;
}

// The display's refreshes: one refresh's time and the period between them.
struct Grid {
  int64_t base = 0;
  int64_t period = 0;  // 0: unknown (no presentation times, or VRR)

  bool known() const { return period > 0; }

  // The last refresh at or before |t|.
  int64_t at_or_before(int64_t t) const {
    return base + floor_div(t - base, period) * period;
  }

  // The first refresh at or after |t|.
  int64_t at_or_after(int64_t t) const {
    return base + floor_div(t - base + period - 1, period) * period;
  }

  // The refresh nearest |t|.
  int64_t nearest(int64_t t) const {
    return base + floor_div(t - base + period / 2, period) * period;
  }
};

struct Options {
  // The filter's gains: how much of a frame's timing error moves its
  // smoothed time (alpha), and the frame length (beta).
  double alpha = 0.1;
  double beta = 0.005;
  // Within this much of a refresh of the midpoint, a frame keeps the last
  // frame's side.
  double hysteresis = 0.15;
  // Frames further apart than this are a new run (a seek, a pause).
  int64_t gap = 250'000'000;
  // A run's first frames don't move the delay (a seek's come late).
  int settle = 8;
  // Two pushed frames within this many frames add a refresh of delay...
  int push_window = 24;
  // ... up to this much delay in all (video this late behind the sound is
  // still below what people notice, about 45 ms).
  int64_t max_delay = 40'000'000;
  // A refresh of delay is taken back after this many frames in a row that
  // would all have fit a refresh earlier, with a quarter refresh to spare.
  int calm = 480;
};

class Scheduler {
 public:
  explicit Scheduler(Options options = Options()) : o_(options) {}

  void set_grid(int64_t refresh_time, int64_t period) {
    grid_.base = refresh_time;
    grid_.period = period;
  }
  const Grid& grid() const { return grid_; }

  // Forget the last frame: the next one starts a new run. The delay stays.
  void reset() { have_last_ = false; }

  // The last frame's smoothed target, for tests and logs.
  int64_t smoothed() const { return smoothed_; }

  // How much later than its target each frame is shown (whole refreshes).
  int64_t delay() const { return delay_; }

  // Whether the last frame missed the refresh it was meant for (too late
  // for its commit deadline) and went on a later one.
  bool pushed() const { return pushed_; }

  // The refresh to show a frame due at |target| on, never before |earliest|
  // (the first refresh a commit made now can reach). Without a grid,
  // |target| itself, or |earliest| if later: what plain mpv does.
  int64_t pick(int64_t target, int64_t earliest) {
    pushed_ = false;
    if (!grid_.known()) {
      have_last_ = false;
      return target > earliest ? target : earliest;
    }
    const int64_t p = grid_.period;
    if (p != delay_period_) {
      // A new display: the delay was in its refreshes.
      delay_ = 0;
      delay_period_ = p;
    }
    smooth(target);
    const int64_t shown = smoothed_ + delay_;
    const int64_t below = grid_.at_or_before(shown);
    const int64_t above = below + p;
    const int64_t to_below = shown - below;  // 0..p-1
    int64_t refresh = to_below * 2 < p ? below : above;
    // Near the midpoint: the side the last frame was on.
    const int64_t from_mid = std::llabs(to_below * 2 - p) / 2;
    if (have_offset_ && from_mid < static_cast<int64_t>(o_.hysteresis * p)) {
      refresh = last_offset_ < 0 ? below : above;
    }
    const int64_t spare = refresh - earliest;
    if (refresh < earliest) {
      refresh = grid_.at_or_after(earliest);
      pushed_ = true;
    }
    last_offset_ = refresh - shown;
    have_offset_ = true;
    if (frames_ > o_.settle) adjust_delay(spare, p);
    return refresh;
  }

 private:
  void smooth(int64_t target) {
    const int64_t dt = target - last_target_;
    if (!have_last_ || dt <= 0 || dt > o_.gap) {
      // A new run.
      smoothed_ = target;
      length_ = 0;
      frames_ = 1;
      have_offset_ = false;
    } else if (length_ <= 0) {
      smoothed_ = target;
      length_ = static_cast<double>(dt);
      frames_ = 2;
    } else {
      const double predicted = static_cast<double>(smoothed_) + length_;
      const double error = static_cast<double>(target) - predicted;
      if (error > length_ / 2 || error < -length_ / 2) {
        // Not the next frame of the same rate (a dropped frame, a new
        // speed): start again from this one.
        smoothed_ = target;
        length_ = static_cast<double>(dt);
        frames_ = 2;
      } else {
        // A run's first frames get the gains of a least-squares line
        // through them (so the frame length settles in a few frames, not
        // hundreds), fading to the steady gains.
        frames_++;
        const double n = static_cast<double>(frames_);
        const double alpha = std::max(o_.alpha, 2 * (2 * n - 1) / (n * (n + 1)));
        const double beta = std::max(o_.beta, 6 / (n * (n + 1)));
        smoothed_ = static_cast<int64_t>(predicted + alpha * error);
        length_ += beta * error;
      }
    }
    have_last_ = true;
    last_target_ = target;
  }

  // After a steady frame that had |spare| before its commit deadline
  // (negative: pushed).
  void adjust_delay(int64_t spare, int64_t p) {
    if (spare < 0) {
      calm_frames_ = 0;
      if (since_push_ < o_.push_window && delay_ + p <= o_.max_delay) {
        delay_ += p;
        since_push_ = o_.push_window;  // this push is used up
      } else {
        since_push_ = 0;
      }
      return;
    }
    if (since_push_ < o_.push_window) since_push_++;
    if (delay_ == 0) return;
    calm_frames_ = spare >= p + p / 4 ? calm_frames_ + 1 : 0;
    if (calm_frames_ >= o_.calm) {
      delay_ -= p;
      calm_frames_ = 0;
    }
  }

  Options o_;
  Grid grid_;
  bool have_last_ = false;
  int64_t last_target_ = 0;
  int64_t smoothed_ = 0;
  double length_ = 0;
  int64_t frames_ = 0;
  bool have_offset_ = false;
  int64_t last_offset_ = 0;
  bool pushed_ = false;
  int64_t delay_ = 0;
  int64_t delay_period_ = 0;
  int since_push_ = 1 << 30;
  int calm_frames_ = 0;
};

// How long before its refresh a frame is committed. A commit takes the
// compositor some time (it varies) to get on screen: with less lead than that
// the frame shows a refresh late, with a refresh more than that a refresh
// early, and the presentation feedback says which happened. In between is
// about a refresh of room, and the middle of it is the place to be.
//
// So a lead that's wrong moves half a refresh, which lands well inside, and
// only when several frames close together say so. A frame that's late once in
// a while was held up (a busy GPU), and more lead wouldn't have helped it:
// moving for each of those took the lead to the early edge, where it bounced
// (docs/PLAYER_PERF.md §6, 2026-12-12).
class Lead {
 public:
  Lead(int64_t initial, int64_t min, int64_t max, int64_t step)
      : value_(initial), min_(min), max_(max), step_(step) {}

  // For a display of this refresh period: 5/8 of a refresh to start (or
  // |initial|, if not 0), within [1 ms, 2 refreshes - 1 ms]. Not half: then
  // the next lead would be a whole refresh, every commit right on one, where
  // the compositor is busy and other windows commit theirs.
  static Lead for_period(int64_t period, int64_t initial = 0) {
    return Lead(initial > 0 ? initial : period * 5 / 8, 1000000,
                2 * period - 1000000, period / 2);
  }

  int64_t value() const { return value_; }

  // A frame meant for the refresh at |intended| was shown at |presented|.
  // Returns -1 if it came early, 1 if late, 0 if on time.
  int on_presented(int64_t intended, int64_t presented, int64_t period) {
    if (period <= 0) return 0;
    int result = 0;
    if (presented >= intended + period / 2) {
      result = 1;
    } else if (presented <= intended - period / 2) {
      result = -1;
    }
    late_ = std::max(0, late_ + (result > 0 ? kWrong : -1));
    early_ = std::max(0, early_ + (result < 0 ? kWrong : -1));
    if (late_ > (longer_needs_ - 1) * kWrong) {
      move(1);
    } else if (early_ > (shorter_needs_ - 1) * kWrong) {
      move(-1);
    }
    return result;
  }

 private:
  // A wrong frame counts this much, a right one takes 1 away.
  static constexpr int kWrong = 16;
  // This many wrong frames close together move the lead. A move that had to
  // be undone needs four times as many the next time, so it settles; undoing
  // one never gets harder.
  static constexpr int kNeeded = 3;
  static constexpr int kMostNeeded = 24;

  void move(int direction) {
    late_ = early_ = 0;
    // Not cut to fit the range: half a step could end near an edge.
    const int64_t to = value_ + direction * step_;
    if (to < min_ || to > max_) return;
    value_ = to;
    if (direction == -last_direction_) {
      int& undone = direction > 0 ? shorter_needs_ : longer_needs_;
      undone = std::min(undone * 4, kMostNeeded);
      last_direction_ = 0;  // undone: nothing left to undo
    } else {
      last_direction_ = direction;
    }
  }

  int64_t value_, min_, max_, step_;
  int late_ = 0, early_ = 0;
  int longer_needs_ = kNeeded, shorter_needs_ = kNeeded;
  int last_direction_ = 0;
};

}  // namespace frame_schedule

#endif  // FRAME_SCHEDULE_H_
