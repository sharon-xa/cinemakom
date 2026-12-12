// Cinemakom: tests for frame_schedule.h against simulated displays and
// videos. Run with tool/test_native.sh (CI runs it on Linux).
//
// A display of a given refresh rate, a video of a given frame rate whose
// target times jitter (mpv's come from the audio clock), and the refresh the
// scheduler picks for each frame. What the screen recording checks
// (tool/screen_cadence.py), checked here: how many refreshes each frame
// stays, and how often that isn't the floor or the ceiling of the frame's
// length in refreshes (a hitch). Rates that drift against the display (29.97
// fps at 60 Hz) need a correction now and then; those are allowed, a few
// more aren't.

#include "../frame_schedule.h"

#include <cmath>
#include <cstdio>
#include <functional>
#include <map>
#include <random>
#include <string>

using frame_schedule::Grid;
using frame_schedule::Lead;
using frame_schedule::Options;
using frame_schedule::Scheduler;

static int failures = 0;

#define CHECK(cond, ...)                                     \
  do {                                                       \
    if (!(cond)) {                                           \
      failures++;                                            \
      std::printf("FAIL %s:%d: %s: ", __FILE__, __LINE__, #cond); \
      std::printf(__VA_ARGS__);                              \
      std::printf("\n");                                     \
    }                                                        \
  } while (0)

struct Run {
  double hz;
  double fps;
  double jitter_ms;  // uniform, plus or minus
  double seconds = 60;
  double phase = 0.37;  // the video's start, in refreshes past one
  double step_ms = 0;   // a step in the targets every 5 s (a clock correction)
  unsigned seed = 1;
  // How long before frame n's target its commit can still reach any later
  // refresh (how early it came, less the draw and the lead). 40 ms if unset.
  std::function<double(int)> margin_ms = nullptr;
  double count_after_s = 0;  // hitches (and shared refreshes) before this
                             // don't count
};

struct Result {
  std::map<int64_t, int> held;  // refreshes a frame stayed -> frames
  int hitches = 0;
  int same_refresh = 0;
  double worst_offset = 0;  // refreshes between a frame's refresh and target
  int frames = 0;
  int64_t delay_max = 0;  // the scheduler's delay, at most and at the end
  int64_t delay_end = 0;
};

// Which refresh each frame is shown on, by |pick| (the scheduler or a
// stand-in).
template <typename Pick>
static Result simulate(const Run& run, Pick pick) {
  const double period = 1e9 / run.hz;
  const int64_t p = static_cast<int64_t>(std::llround(period));
  const int64_t base = 1'000'000'000'000;  // the first refresh
  std::mt19937 rng(run.seed);
  std::uniform_real_distribution<double> jitter(-run.jitter_ms * 1e6,
                                                run.jitter_ms * 1e6);
  const double length = 1e9 / run.fps;
  const double length_refreshes = length / static_cast<double>(p);
  const int64_t lo = static_cast<int64_t>(std::floor(length_refreshes + 1e-9));
  const int64_t hi = static_cast<int64_t>(std::ceil(length_refreshes - 1e-9));
  Result r;
  const int count = static_cast<int>(run.seconds * run.fps);
  int64_t last_refresh = 0;
  double step = 0;
  for (int n = 0; n < count; n++) {
    if (run.step_ms != 0 && n > 0 && n % static_cast<int>(5 * run.fps) == 0) {
      step += run.step_ms * 1e6;
    }
    const double ideal = static_cast<double>(base) + run.phase * period +
                         n * length + step;
    const int64_t target = static_cast<int64_t>(ideal + jitter(rng));
    const double margin = run.margin_ms ? run.margin_ms(n) : 40;
    const int64_t earliest = target - static_cast<int64_t>(margin * 1e6);
    const int64_t refresh = pick(target, earliest, base, p);
    const double offset =
        std::fabs(static_cast<double>(refresh) - ideal) / static_cast<double>(p);
    if (n > 0) {
      const int64_t held = (refresh - last_refresh) / p;
      r.held[held]++;
      if (n >= run.count_after_s * run.fps) {
        if (held == 0) r.same_refresh++;
        if (held != lo && held != hi) r.hitches++;
      }
      if (offset > r.worst_offset) r.worst_offset = offset;
    }
    last_refresh = refresh;
    r.frames++;
  }
  return r;
}

static Result with_scheduler(const Run& run, Options options = Options()) {
  Scheduler s(options);
  bool grid = false;
  int64_t delay_max = 0;
  Result r = simulate(run, [&](int64_t target, int64_t earliest, int64_t base,
                               int64_t p) {
    if (!grid) {
      s.set_grid(base, p);
      grid = true;
    }
    const int64_t refresh = s.pick(target, earliest);
    delay_max = std::max(delay_max, s.delay());
    return refresh;
  });
  r.delay_max = delay_max;
  r.delay_end = s.delay();
  return r;
}

// The stand-in without smoothing or hysteresis: each target to its nearest
// refresh. The test must be able to tell it apart.
static Result naive(const Run& run) {
  return simulate(run, [](int64_t target, int64_t, int64_t base, int64_t p) {
    Grid g;
    g.base = base;
    g.period = p;
    return g.nearest(target);
  });
}

static std::string describe(const Run& run, const Result& r) {
  std::string held;
  for (auto& [k, v] : r.held) {
    held += std::to_string(k) + ":" + std::to_string(v) + " ";
  }
  char buf[256];
  std::snprintf(buf, sizeof buf,
                "%.3f fps at %.3f Hz, jitter %.1f ms, phase %.2f: hitches %d, "
                "held {%s}, worst offset %.2f refreshes",
                run.fps, run.hz, run.jitter_ms, run.phase, r.hitches,
                held.c_str(), r.worst_offset);
  return buf;
}

// Corrections a drift between the rates needs over the run: the drift in
// refreshes, and one for the start.
static int allowed(const Run& run) {
  const double length_refreshes = run.hz / run.fps;
  const double nearest = std::round(length_refreshes);
  if (std::fabs(length_refreshes - nearest) > 0.05) {
    return 0;  // not near an integer: the floor/ceiling pattern needs none
  }
  const double drift =
      std::fabs(length_refreshes - nearest) * run.seconds * run.fps;
  return static_cast<int>(std::ceil(drift)) * 2 + 1;
}

static void cadences() {
  const double rates[][2] = {
      {60, 23.976}, {60, 24},    {60, 25},     {60, 29.97}, {60, 30},
      {60, 50},     {60, 59.94}, {60, 60},     {120, 23.976}, {120, 24},
      {120, 25},    {120, 29.97}, {120, 30},   {120, 50},   {120, 59.94},
      {120, 60},    {59.94, 23.976}, {59.94, 29.97}, {144, 23.976}, {75, 24},
  };
  const double jitters[] = {0, 0.3, 1, 2};
  const double phases[] = {0.0, 0.25, 0.37, 0.5, 0.75, 0.99};
  int runs = 0;
  for (auto& rate : rates) {
    for (double jitter : jitters) {
      for (double phase : phases) {
        Run run{rate[0], rate[1], jitter};
        run.phase = phase;
        run.seed = static_cast<unsigned>(runs + 1);
        Result r = with_scheduler(run);
        runs++;
        CHECK(r.hitches <= allowed(run), "%s (allowed %d)",
              describe(run, r).c_str(), allowed(run));
        CHECK(r.same_refresh == 0, "two frames on one refresh: %s",
              describe(run, r).c_str());
        CHECK(r.delay_max == 0, "frames in time need no delay: %s",
              describe(run, r).c_str());
        // Shown within 0.75 of a refresh of its (unjittered) target, and
        // within a refresh plus the jitter for the jittered ones.
        CHECK(r.worst_offset <= 0.75 + jitter * 1e6 * rate[0] / 1e9,
              "far from its target: %s", describe(run, r).c_str());
      }
    }
  }
  std::printf("cadences: %d runs\n", runs);
}

static void steps() {
  // The audio clock corrects the video by a step now and then.
  const double rates[][2] = {{60, 23.976}, {60, 29.97}, {120, 23.976}};
  for (auto& rate : rates) {
    for (double step : {1.0, -1.0, 5.0, -5.0}) {
      Run run{rate[0], rate[1], 0.5};
      run.step_ms = step;
      Result r = with_scheduler(run);
      // One correction a step at most (12 steps a minute), on top of the
      // drift's.
      CHECK(r.hitches <= allowed(run) + 12, "%s, steps of %.0f ms",
            describe(run, r).c_str(), step);
      CHECK(r.same_refresh == 0, "%s", describe(run, r).c_str());
    }
  }
}

static void naive_fails() {
  // The control: nearest-refresh rounding hitches where the targets jitter
  // around a midpoint, so the checks above can see the problem.
  Run run{60, 30, 1};
  run.phase = 0.5;
  Result n = naive(run);
  Result s = with_scheduler(run);
  CHECK(n.hitches > 100, "the naive pick should hitch: %s",
        describe(run, n).c_str());
  CHECK(s.hitches <= allowed(run), "%s", describe(run, s).c_str());
  std::printf("control: naive %d hitches, scheduler %d (30 fps at 60 Hz, "
              "1 ms jitter at the midpoint)\n",
              n.hitches, s.hitches);
}

// Frames that come later and later, then catch up, as mpv's do on
// PulseAudio (docs/PLAYER_PERF.md §6): how early each comes slides from a
// frame's length down to 7 ms, a millisecond a frame, then jumps back. The
// draw takes 3 ms and the lead is 1.25 refreshes (Hyprland's).
static std::function<double(int)> sliding(double hz, double fps) {
  const double length = 1000 / fps;
  const double lead = 1.25 * 1000 / hz;
  const int frames = static_cast<int>(length - 7) + 1;
  return [=](int n) { return length - (n % frames) - 3 - lead; };
}

static void late_frames() {
  const double rates[][2] = {{60, 23.976}, {60, 25},  {60, 29.97},
                             {60, 50},     {60, 60},  {120, 23.976},
                             {144, 23.976}, {59.94, 23.976}};
  for (auto& rate : rates) {
    for (double phase : {0.0, 0.37, 0.5, 0.8}) {
      Run run{rate[0], rate[1], 2};
      run.phase = phase;
      run.margin_ms = sliding(rate[0], rate[1]);
      run.count_after_s = 3;
      Result r = with_scheduler(run);
      CHECK(r.hitches <= allowed(run), "late frames: %s, delay %.1f ms",
            describe(run, r).c_str(), r.delay_end / 1e6);
      CHECK(r.same_refresh == 0, "%s", describe(run, r).c_str());
      CHECK(r.delay_max <= 40'000'000, "delay %.1f ms: %s",
            r.delay_max / 1e6, describe(run, r).c_str());
      // The control: without a delay the same frames hitch. (At 60 fps
      // every frame misses its refresh the same way, a steady offset: no
      // hitch either way.)
      Options none;
      none.max_delay = 0;
      Result n = with_scheduler(run, none);
      CHECK(rate[1] >= 60 || n.hitches > 20,
            "without a delay these should hitch: %s", describe(run, n).c_str());
      if (phase == 0.37) {
        std::printf("late frames, %.3f fps at %.2f Hz: %d hitches with a "
                    "%.1f ms delay, %d without\n",
                    rate[1], rate[0], r.hitches, r.delay_end / 1e6, n.hitches);
      }
    }
  }
}

static void delay_recovers() {
  // Late for 10 s (a burst of load), then in time: the delay goes back to 0,
  // a refresh at a time, each step one hitch at most.
  Run run{60, 23.976, 1};
  auto late = sliding(60, 23.976);
  run.margin_ms = [&](int n) { return n < 240 ? late(n) : 40.0; };
  run.count_after_s = 10;
  Result r = with_scheduler(run);
  CHECK(r.delay_max > 0, "a delay while late");
  CHECK(r.delay_end == 0, "back to 0: %.1f ms", r.delay_end / 1e6);
  CHECK(r.hitches <= static_cast<int>(r.delay_max / 16'666'667) + 1,
        "after: %s", describe(run, r).c_str());
}

static void one_late_frame() {
  // A single late frame now and then (a busy moment) moves nothing.
  Run run{60, 23.976, 1};
  run.margin_ms = [](int n) { return n % 100 == 50 ? -30.0 : 40.0; };
  Result r = with_scheduler(run);
  CHECK(r.delay_max == 0, "delay %.1f ms", r.delay_max / 1e6);
}

static void no_grid() {
  // Without presentation times, the target itself, or the earliest time.
  Scheduler s;
  CHECK(s.pick(1000, 500) == 1000, "target");
  CHECK(s.pick(1000, 2000) == 2000, "earliest");
}

static void earliest() {
  // A frame that can't make its refresh goes to the first one it can.
  Scheduler s;
  const int64_t p = 16'666'667;
  s.set_grid(0, p);
  const int64_t r = s.pick(10 * p, 12 * p + 1);
  CHECK(r == 13 * p, "first reachable refresh: %lld", (long long)(r / p));
  // A seek: a target far behind the last starts a new run, nearest again.
  const int64_t back = s.pick(3 * p + p / 4, 0);
  CHECK(back == 3 * p, "after a seek back: %lld", (long long)(back / p));
}

static void grid_moves() {
  // New presentation times shift the grid a little; the cadence holds.
  Scheduler s;
  const int64_t p = 16'666'667;
  int64_t base = 0;
  s.set_grid(base, p);
  const double length = 1e9 / 23.976;
  int64_t last = 0;
  int bad = 0;
  for (int n = 0; n < 2000; n++) {
    if (n % 7 == 0) {
      base += (n % 2 ? 40'000 : -40'000);  // 40 us either way
      s.set_grid(base, p);
    }
    const int64_t target =
        static_cast<int64_t>(0.37 * p + n * length);
    const int64_t r = s.pick(target, target - 40'000'000);
    if (n > 0) {
      const double held = static_cast<double>(r - last) / p;
      if (std::fabs(held - 2) > 0.1 && std::fabs(held - 3) > 0.1) bad++;
    }
    last = r;
  }
  CHECK(bad == 0, "cadence with a moving grid: %d", bad);
}

// A compositor that shows a commit at the first refresh at least a deadline
// after it; the deadline varies between |deadline| and |deadline| + |spread|
// from frame to frame (its own render time).
static void lead_converges(int64_t p, int64_t deadline, int64_t spread = 0,
                           int64_t initial = 0) {
  Lead lead = Lead::for_period(p, initial);
  std::mt19937 rng(7);
  std::uniform_int_distribution<int64_t> vary(0, spread);
  int late = 0, early = 0, wrong_after = 0;
  for (int n = 0; n < 2000; n++) {
    const int64_t intended = (n + 10) * 3 * p;
    const int64_t commit = intended - lead.value();
    Grid g;
    g.base = 0;
    g.period = p;
    const int64_t shown = g.at_or_after(commit + deadline + vary(rng));
    const int result = lead.on_presented(intended, shown, p);
    if (result > 0) late++;
    if (result < 0) early++;
    if (result != 0 && n >= 200) wrong_after++;
  }
  CHECK(wrong_after == 0,
        "late or early after settling: %d (period %.2f, deadline %.2f + %.2f "
        "ms, lead %.2f)",
        wrong_after, p / 1e6, deadline / 1e6, spread / 1e6, lead.value() / 1e6);
  std::printf("lead: period %.2f ms, deadline %.2f + %.2f ms, start %.2f -> "
              "%.2f ms, %d late and %d early while settling\n",
              p / 1e6, deadline / 1e6, spread / 1e6,
              (initial > 0 ? initial : p * 5 / 8) / 1e6, lead.value() / 1e6, late,
              early);
}

// The laptop's Hyprland (docs/PLAYER_PERF.md §6, 2026-12-12): a commit takes
// |low| to |high| to reach a refresh, and now and then (a busy GPU) far
// longer, whatever the lead. Those frames are late and nothing helps them;
// they mustn't move the lead to where the other frames come early.
static void lead_ignores_spikes(int64_t p, int64_t low, int64_t high,
                                double spikes, unsigned seed) {
  Lead lead = Lead::for_period(p);
  std::mt19937 rng(seed);
  std::uniform_int_distribution<int64_t> vary(low, high);
  std::uniform_int_distribution<int64_t> spike(high, 2 * p + high);
  std::uniform_real_distribution<double> chance(0, 1);
  Grid g;
  g.base = 0;
  g.period = p;
  int spiked = 0, wrong = 0, early = 0;
  for (int n = 0; n < 20000; n++) {
    const int64_t intended = (n + 10) * 3 * p;
    const bool busy = chance(rng) < spikes;
    const int64_t took = busy ? spike(rng) : vary(rng);
    const int64_t shown = g.at_or_after(intended - lead.value() + took);
    const int result = lead.on_presented(intended, shown, p);
    if (n < 200) continue;
    if (busy) {
      spiked++;
    } else if (result != 0) {
      wrong++;
      if (result < 0) early++;
    }
  }
  // A chance cluster of spikes may try another lead once in these 20000
  // frames (14 minutes of film): three frames tell it to go back.
  CHECK(wrong <= 3,
        "%d normal frames off (%d early) around %d spikes (%.1f-%.1f ms, "
        "seed %u, lead %.2f)",
        wrong, early, spiked, low / 1e6, high / 1e6, seed, lead.value() / 1e6);
}

// A rough start (opening a 4K film in power-saver): for |busy| frames many
// commits are held up, then it's calm. The lead must be back at once.
static void lead_after_rough_start(unsigned seed) {
  const int64_t p = 16'666'667;
  Lead lead = Lead::for_period(p);
  std::mt19937 rng(seed);
  std::uniform_int_distribution<int64_t> vary(6'000'000, 12'500'000);
  std::uniform_int_distribution<int64_t> held(20'000'000, 45'000'000);
  std::uniform_real_distribution<double> chance(0, 1);
  Grid g;
  g.base = 0;
  g.period = p;
  int early = 0;
  for (int n = 0; n < 2000; n++) {
    const int64_t intended = (n + 10) * 3 * p;
    const int64_t took = n < 120 && chance(rng) < 0.3 ? held(rng) : vary(rng);
    const int64_t shown = g.at_or_after(intended - lead.value() + took);
    if (lead.on_presented(intended, shown, p) < 0) early++;
  }
  CHECK(early <= 9, "%d frames early after a rough start (seed %u, lead %.2f)",
        early, seed, lead.value() / 1e6);
}

static void leads() {
  const int64_t hz60 = 16'666'667, hz120 = 8'333'333, hz200 = 5'000'000;
  lead_converges(hz60, 3'000'000);    // KWin-like: a few ms
  lead_converges(hz60, 12'000'000);   // most of a refresh
  lead_converges(hz60, 20'000'000);   // more than a refresh
  lead_converges(hz60, 2'000'000, 4'000'000);  // varying by 4 ms
  lead_converges(hz120, 2'000'000);
  lead_converges(hz120, 2'000'000, 3'000'000);
  lead_converges(hz200, 2'500'000);
  lead_converges(hz200, 2'000'000, 1'500'000);
  // Too early: a lead left from a slower display comes down.
  lead_converges(hz200, 2'000'000, 0, 9'000'000);
  lead_converges(hz60, 3'000'000, 0, 30'000'000);
  for (unsigned seed = 1; seed <= 20; seed++) {
    lead_ignores_spikes(hz60, 5'000'000, 8'300'000, 0.005, seed);
    lead_ignores_spikes(hz60, 6'000'000, 12'500'000, 0.01, seed);
    lead_ignores_spikes(hz120, 2'000'000, 4'000'000, 0.01, seed);
    lead_after_rough_start(seed);
  }
}

int main() {
  cadences();
  steps();
  naive_fails();
  no_grid();
  earliest();
  grid_moves();
  late_frames();
  delay_recovers();
  one_late_frame();
  leads();
  if (failures > 0) {
    std::printf("%d failed\n", failures);
    return 1;
  }
  std::printf("frame_schedule: all passed\n");
  return 0;
}
