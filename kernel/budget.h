// SPDX-License-Identifier: GPL-3.0-or-later

// The process budget (--process-limit): which guest process makes room for another when the
// guest may have no more than a fixed number of host processes at once.
//
// Android 12 and later count the processes an app forks itself, over all apps together, and
// end the oldest of them beyond 32 (ActivityManager's PhantomProcessList). The oldest is
// launchd, so one process too many ends iOS. Under a budget ikernel never gets there: before
// it makes a process it ends an idle one, as iOS's own jetsam does, and launchd starts that
// one again when somebody asks for its service.
//
// Only the choice is here, with no state and no host calls, so that tests/host/budgettest.cpp
// can run it anywhere. kernel/proc.cpp counts, kills and waits.
#pragma once

#include <cstdint>
#include <cstdlib>
#include <string>
#include <string_view>

namespace idroid::budget {

// The least --process-limit takes: the essential processes, an app and one to start another.
inline constexpr int kMinLimit = 20;

// From what is missed least to what is never ended.
enum Band : int {
  kWidget = 0,     // widget, poster, wallpaper and complication extensions
  kExtension = 1,  // other extensions and WebKit's helpers
  kDaemon = 2,     // daemons launchd starts on demand
  kApp = 3,        // apps that are not in front
  kService = 4,    // services most of the system asks, which can be started again
  kForeground = 5, // the app in front
  kEssential = 6,  // what the system does not survive, or loses its clients' state with
};

// What the choice may do. The defaults are what a boot needs to get anywhere (see
// docs/standard-mode.md): a boot at 24 and 28 places that ended daemons two seconds old, busy or not,
// ended 2,000 of them in ten minutes, and each was started again by the client that waited for it.
struct Policy {
  // A process younger than this is left alone: it has not answered whoever asked for it yet.
  int64_t min_age_ns = 6'000'000'000;
  // xpcproxy becomes the daemon it was started for; one that never does is stuck.
  int64_t stuck_ns = 8'000'000'000;
  // To be ended for room, a process must have used no processor for this long.
  int64_t min_idle_ns = 3'000'000'000;
  // A process ended this many times within the window is not ended again: whoever keeps asking
  // for it needs it, and ending it only makes room for what that costs. 0 turns this off.
  int pin_after = 2;
  int64_t pin_window_ns = 120'000'000'000;
};

// "age=6000,idle=3000,stuck=8000,pin=2,window=120000": milliseconds but for pin. What is not named
// keeps its default. For trying a policy without building (the environment variable IDROID_BUDGET).
inline Policy parse_policy(const char* spec) {
  Policy p;
  if (!spec) return p;
  std::string_view rest(spec);
  while (!rest.empty()) {
    const size_t comma = rest.find(',');
    const std::string_view item = rest.substr(0, comma);
    rest = comma == std::string_view::npos ? std::string_view() : rest.substr(comma + 1);
    const size_t eq = item.find('=');
    if (eq == std::string_view::npos) continue;
    const std::string_view key = item.substr(0, eq);
    const std::string num(item.substr(eq + 1));
    char* end = nullptr;
    const long long v = strtoll(num.c_str(), &end, 10);
    if (end == num.c_str() || v < 0) continue;
    if (key == "age") p.min_age_ns = v * 1'000'000;
    else if (key == "idle") p.min_idle_ns = v * 1'000'000;
    else if (key == "stuck") p.stuck_ns = v * 1'000'000;
    else if (key == "window") p.pin_window_ns = v * 1'000'000;
    else if (key == "pin") p.pin_after = static_cast<int>(v);
  }
  return p;
}

inline std::string_view basename(std::string_view path) {
  const size_t slash = path.rfind('/');
  return slash == std::string_view::npos ? path : path.substr(slash + 1);
}

// Must agree with standardEssentialLabels in tools/fwprep/standard.go: launchd restarts a
// KeepAlive job at once, so a job that may be ended must not have it, and one that has lost
// it must not be needed all the time.
inline bool is_essential(std::string_view path) {
  static constexpr std::string_view kNames[] = {
      "launchd",           "SpringBoard",  "backboardd", "runningboardd",   "notifyd",
      "configd",           "logd",         "cfprefsd",   "lsd",             "containermanagerd",
      "usermanagerd",      "securityd",    "keybagd",    "idroid-installd", "idroid-dns",
      "MobileFileIntegrity", "Carousel",
  };
  const std::string_view base = basename(path);
  for (std::string_view n : kNames)
    if (base == n) return true;
  return false;
}

inline bool is_service(std::string_view path) {
  static constexpr std::string_view kNames[] = {
      "tccd",        "trustd",   "fontservicesd", "iconservicesagent", "distnoted",
      "PosterBoard", "audiomxd", "mDNSResponder", "installcoordinationd", "cameracaptured",
      "mediaplaybackd", "videocodecd",
  };
  const std::string_view base = basename(path);
  for (std::string_view n : kNames)
    if (base == n) return true;
  return false;
}

inline bool is_proxy(std::string_view path) { return basename(path) == "xpcproxy"; }

// `foreground`: the role RunningBoard gave the process (TASK_FOREGROUND_APPLICATION).
// `early`: proc::is_early_shed_appex, the extensions iDroid sheds first under low memory too.
inline Band band_of(std::string_view path, bool foreground, bool early) {
  if (is_essential(path)) return kEssential;
  if (is_service(path)) return kService;
  if (path.find(".appex/") != std::string_view::npos) return early ? kWidget : kExtension;
  if (path.find("com.apple.WebKit.") != std::string_view::npos) return kExtension;
  if (path.find(".app/") != std::string_view::npos) return foreground ? kForeground : kApp;
  return kDaemon;
}

struct Candidate {
  std::string_view path;
  Band band;
  int64_t born_ns;    // when it was started
  int64_t active_ns;  // when it was last seen to have used the processor
  bool dying;         // sent SIGKILL or exiting: its place is coming free by itself
  bool pinned = false;  // ended often enough lately that it is not ended again (Policy::pin_after)
};

// How long a process counts as idle, weighed by what ending it costs: a widget idle for a
// second goes before a daemon idle for three, and a service has to be idle for eight.
inline int64_t idle_score(const Candidate& c, int64_t now) {
  static constexpr int64_t kWeight[] = {1, 2, 3, 6, 8};
  const int64_t since = c.active_ns > c.born_ns ? c.active_ns : c.born_ns;
  const int64_t idle = now > since ? now - since : 0;
  return idle / kWeight[c.band];
}

inline bool may_end(const Candidate& c, int64_t now, const Policy& pol = Policy()) {
  if (c.dying || c.pinned || c.band >= kForeground) return false;
  return now - c.born_ns >= (is_proxy(c.path) ? pol.stuck_ns : pol.min_age_ns);
}

// The index of the process to end, or -1 where none may be. `min_idle_ns`: only one idle at
// least this long (the spare place kept free between starts; 0 when a place is needed now).
inline int pick_victim(const Candidate* c, int n, int64_t now, int64_t min_idle_ns = 0,
                       const Policy& pol = Policy()) {
  int best = -1;
  int64_t best_score = -1;
  for (int i = 0; i < n; ++i) {
    if (!may_end(c[i], now, pol)) continue;
    const int64_t since = c[i].active_ns > c[i].born_ns ? c[i].active_ns : c[i].born_ns;
    if (now - since < min_idle_ns) continue;
    const int64_t score = idle_score(c[i], now);
    if (score > best_score || (score == best_score && c[i].band < c[best].band)) {
      best = i;
      best_score = score;
    }
  }
  return best;
}

}  // namespace idroid::budget
