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

// A process younger than this is left alone: it has not answered whoever asked for it yet.
inline constexpr int64_t kMinAgeNs = 2'000'000'000;
// xpcproxy becomes the daemon it was started for; one that never does is stuck.
inline constexpr int64_t kStuckNs = 15'000'000'000;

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
};

// How long a process counts as idle, weighed by what ending it costs: a widget idle for a
// second goes before a daemon idle for three, and a service has to be idle for eight.
inline int64_t idle_score(const Candidate& c, int64_t now) {
  static constexpr int64_t kWeight[] = {1, 2, 3, 6, 8};
  const int64_t since = c.active_ns > c.born_ns ? c.active_ns : c.born_ns;
  const int64_t idle = now > since ? now - since : 0;
  return idle / kWeight[c.band];
}

inline bool may_end(const Candidate& c, int64_t now) {
  if (c.dying || c.band >= kForeground) return false;
  return now - c.born_ns >= (is_proxy(c.path) ? kStuckNs : kMinAgeNs);
}

// The index of the process to end, or -1 where none may be. `min_idle_ns`: only one idle at
// least this long (the spare place kept free between starts; 0 when a place is needed now).
inline int pick_victim(const Candidate* c, int n, int64_t now, int64_t min_idle_ns = 0) {
  int best = -1;
  int64_t best_score = -1;
  for (int i = 0; i < n; ++i) {
    if (!may_end(c[i], now)) continue;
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
