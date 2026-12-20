// SPDX-License-Identifier: GPL-3.0-or-later

// The process budget (--process-limit): who makes room (kernel/budget.h), and that the guest
// never has more host processes than it was given (kernel/proc.cpp). The second half runs the
// kernel's own fork() on real Linux processes, several starting others at once, while a process
// outside the table counts them.
#include <dirent.h>
#include <sys/wait.h>
#include <unistd.h>

#include "../../kernel/proc.cpp"

namespace idroid {
char g_exe_path[1024];
}

namespace {

namespace b = idroid::budget;
namespace p = idroid::proc;
namespace shm = idroid::shm;

int failures = 0;

void expect(bool ok, const char* what) {
  printf("%s  %s\n", ok ? "ok    " : "FAILED", what);
  fflush(stdout);
  if (!ok) ++failures;
}

constexpr int64_t kS = 1'000'000'000;

b::Candidate at(const char* path, int64_t born, int64_t active, bool foreground = false) {
  return {path, b::band_of(path, foreground, p::is_early_shed_appex(path)), born, active, false};
}

void policy() {
  const int64_t now = 1000 * kS;
  const char* app = "/private/var/containers/Bundle/Application/X/Notes.app/Notes";
  const char* widget = "/Applications/Weather.app/PlugIns/WeatherWidget.appex/WeatherWidget";
  const char* share = "/Applications/Files.app/PlugIns/Folder.appex/Folder";
  const char* daemon = "/usr/libexec/duetexpertd";

  expect(b::band_of("/sbin/launchd", false, false) == b::kEssential &&
             b::band_of("/System/Library/CoreServices/SpringBoard.app/SpringBoard", false, false) == b::kEssential &&
             b::band_of("/System/Library/CoreServices/Carousel.app/Carousel", false, false) == b::kEssential &&
             b::band_of("/usr/libexec/backboardd", false, false) == b::kEssential,
         "launchd, SpringBoard, a watch's Carousel and backboardd are essential");
  expect(b::band_of(app, true, false) == b::kForeground && b::band_of(app, false, false) == b::kApp,
         "an app's band follows RunningBoard's role");
  expect(b::band_of(widget, false, p::is_early_shed_appex(widget)) == b::kWidget &&
             b::band_of(share, false, p::is_early_shed_appex(share)) == b::kExtension &&
             b::band_of("/S/WebKit.framework/XPCServices/com.apple.WebKit.GPU.xpc/com.apple.WebKit.GPU", false,
                        false) == b::kExtension,
         "widgets go before interactive extensions and WebKit's helpers");
  expect(b::band_of("/System/Library/CoreServices/SpringBoard.app/PlugIns/X.appex/X", false, false) ==
             b::kExtension,
         "an extension inside SpringBoard's bundle is not SpringBoard");
  {
    // Nothing essential or in front is ever chosen, however long idle.
    b::Candidate c[] = {at("/sbin/launchd", 0, 0), at("/usr/sbin/cfprefsd", 0, 0), at(app, 0, 0, true)};
    expect(b::pick_victim(c, 3, now) == -1, "essential processes and the app in front stay");
  }
  {
    b::Candidate c[] = {at(daemon, 0, now - 10 * kS), at("/usr/libexec/homed", 0, now - 60 * kS),
                        at("/usr/libexec/remindd", 0, now - 30 * kS)};
    expect(b::pick_victim(c, 3, now) == 1, "of like processes the longest idle goes");
  }
  {
    b::Candidate c[] = {at(daemon, 0, now - 20 * kS), at(widget, 0, now - 20 * kS), at(app, 0, now - 20 * kS),
                        at("/usr/libexec/tccd", 0, now - 20 * kS)};
    expect(b::pick_victim(c, 4, now) == 1, "idle alike, the widget goes");
  }
  {
    b::Candidate c[] = {at(widget, 0, now - 3 * kS), at(app, 0, now - 600 * kS)};
    expect(b::pick_victim(c, 2, now) == 1, "an app long unused goes before a widget at work");
  }
  {
    b::Candidate c[] = {at(daemon, now - kS, now - kS), at("/usr/libexec/xpcproxy", now - 5 * kS, 0)};
    expect(b::pick_victim(c, 2, now) == -1, "a process just started, and xpcproxy on its way, stay");
    c[1].born_ns = now - 20 * kS;
    expect(b::pick_victim(c, 2, now) == 1, "an xpcproxy that never became its daemon goes");
  }
  {
    b::Candidate c[] = {at(daemon, 0, now - 5 * kS)};
    expect(b::pick_victim(c, 1, now, 15 * kS) == -1 && b::pick_victim(c, 1, now) == 0,
           "the spare place is made of long idle processes only");
    c[0].dying = true;
    expect(b::pick_victim(c, 1, now) == -1, "a process already ending is not chosen again");
  }
  {
    // A daemon whose client starts it again each time it is ended is kept: ending it makes room for nothing.
    b::Candidate c[] = {at(daemon, 0, now - 60 * kS), at("/usr/libexec/homed", 0, now - 20 * kS)};
    c[0].pinned = true;
    expect(b::pick_victim(c, 2, now) == 1, "a daemon that keeps coming back is not ended again");
    c[1].pinned = true;
    expect(b::pick_victim(c, 2, now) == -1, "and where all keep coming back, none is ended");
  }
  {
    const b::Policy def;
    const b::Policy q = b::parse_policy("age=1000,idle=500,pin=3,window=60000,stuck=2000");
    expect(q.min_age_ns == kS && q.min_idle_ns == kS / 2 && q.pin_after == 3 && q.pin_window_ns == 60 * kS &&
               q.stuck_ns == 2 * kS,
           "a policy is read from a string, in milliseconds");
    const b::Policy r = b::parse_policy("junk,age=-5,=7,pin=x,idle=250");
    expect(r.min_age_ns == def.min_age_ns && r.pin_after == def.pin_after && r.min_idle_ns == kS / 4 &&
               b::parse_policy(nullptr).stuck_ns == def.stuck_ns,
           "what is not named, or not a number of milliseconds, keeps its default");
    // A process 5 seconds old is young under the default and not under a policy that says 2.
    b::Candidate c[] = {at(daemon, now - 5 * kS, now - 5 * kS)};
    expect(b::pick_victim(c, 1, now) == -1 && b::pick_victim(c, 1, now, 0, b::parse_policy("age=2000")) == 0,
           "the policy sets how young a process is spared");
  }
}

// ---- the ceiling ----

struct Shared {
  std::atomic<int> started, refused, told_later, peak, samples, stop;
};

// The processes of session `sid` that run, as Android counts a package's: not zombies.
int running_in_session(pid_t sid, pid_t except) {
  int n = 0;
  DIR* d = opendir("/proc");
  if (!d) return -1;
  while (dirent* e = readdir(d)) {
    const int pid = atoi(e->d_name);
    if (pid <= 0 || pid == except) continue;
    char name[48], line[512];
    snprintf(name, sizeof name, "/proc/%d/stat", pid);
    FILE* f = fopen(name, "re");
    if (!f) continue;
    const bool got = fgets(line, sizeof line, f) != nullptr;
    fclose(f);
    const char* q = got ? strrchr(line, ')') : nullptr;
    char state = 0;
    int ppid, pgrp, session = 0;
    if (q && sscanf(q + 1, " %c %d %d %d", &state, &ppid, &pgrp, &session) == 4 && session == sid &&
        state != 'Z' && state != 'X')
      ++n;
  }
  closedir(d);
  return n;
}

void name_self(const char* path) {
  shm::Hold h(p::g->lock);
  snprintf(p::self().path, sizeof p::self().path, "%s", path);
}

[[noreturn]] void daemon_main(const char* path) {
  name_self(path);
  for (;;) pause();
}

// What launchd is to the guest: the first process, the parent of all, starting more than fit.
void ceiling(int limit, int starters, int each) {
  auto* sh = shm::make<Shared>();
  fflush(stdout);
  const pid_t init = ::fork();
  if (init == 0) {
    ::setsid();
    const pid_t sid = getpid();
    p::g_process_limit = limit;
    idroid::ipc::init(1);
    p::init_first(1);
    name_self("/sbin/launchd");
    const pid_t counter = ::fork();  // outside the guest's table, and not counted
    if (counter == 0) {
      while (!sh->stop.load()) {
        const int n = running_in_session(sid, getpid());
        int peak = sh->peak.load();
        while (n > peak && !sh->peak.compare_exchange_weak(peak, n)) {}
        ++sh->samples;
      }
      _exit(0);
    }
    // Processes that start others themselves, at the same time as launchd does.
    for (int s = 0; s < starters; ++s) {
      const auto r = p::fork();
      if (r.err) { ++sh->refused; continue; }
      if (r.v1 == 1) {
        name_self("/usr/libexec/backboardd");  // essential: never ended itself
        for (int i = 0; i < each; ++i) {
          const auto c = p::fork();
          if (c.err) { ++sh->refused; continue; }
          if (c.v1 == 1) daemon_main("/usr/libexec/duetexpertd");
          ++sh->started;
        }
        for (;;) pause();
      }
    }
    // launchd waits hardly at all for a place (kLaunchdWaitNs): what it is told it tries again,
    // as it does for the jobs it could not start.
    for (int i = 0, tries = 0; i < each;) {
      const auto c = p::fork();
      if (c.err) {
        if (++tries > 600) { ++sh->refused; ++i; continue; }
        ++sh->told_later;
        usleep(100'000);
        continue;
      }
      if (c.v1 == 1) daemon_main("/usr/libexec/homed");
      ++sh->started;
      ++i;
      tries = 0;
    }
    const int want = each * (starters + 1);
    for (int i = 0; i < 1200 && sh->started + sh->refused < want; ++i) usleep(100'000);
    sh->stop = 1;
    int32_t pids[p::kMaxProcs];
    const int n = p::host_pids(pids, p::kMaxProcs);
    for (int i = 0; i < n; ++i)
      if (pids[i] != getpid()) ::kill(pids[i], SIGKILL);
    waitpid(counter, nullptr, 0);
    _exit(0);
  }
  int status = 0;
  waitpid(init, &status, 0);
  const int want = each * (starters + 1);
  printf("limit %d: started %d of %d, refused %d, launchd told to try again %d times, most at once %d (%d looks)\n",
         limit, sh->started.load(), want, sh->refused.load(), sh->told_later.load(), sh->peak.load(),
         sh->samples.load());
  expect(WIFEXITED(status) && WEXITSTATUS(status) == 0, "the first process lived to the end");
  expect(sh->samples > 10 && sh->peak <= limit, "never more processes than the limit");
  expect(sh->started == want && sh->refused == 0, "every start found a place");
}

// Where nothing may be ended a start is refused, not let through.
void refusal() {
  auto* sh = shm::make<Shared>();
  fflush(stdout);
  const pid_t init = ::fork();
  if (init == 0) {
    p::g_process_limit = b::kMinLimit;
    idroid::ipc::init(1);
    p::init_first(1);
    name_self("/sbin/launchd");
    for (int i = 0; i < b::kMinLimit; ++i) {
      const auto c = p::fork();
      if (c.err) {
        sh->refused = c.err;
        break;
      }
      if (c.v1 == 1) daemon_main("/usr/sbin/cfprefsd");
      ++sh->started;
    }
    int32_t pids[p::kMaxProcs];
    const int n = p::host_pids(pids, p::kMaxProcs);
    for (int i = 0; i < n; ++i)
      if (pids[i] != getpid()) ::kill(pids[i], SIGKILL);
    _exit(0);
  }
  int status = 0;
  waitpid(init, &status, 0);
  expect(status == 0 && sh->started == b::kMinLimit - 1 && sh->refused == idroid::darwin::EAGAIN_,
         "with essential processes only, a start too many gets EAGAIN");
}

}  // namespace

int main() {
  policy();
  // The policy of a test that ends fifty processes in a minute: young is under half a second, busy
  // under a fifth, and names are not kept (every fake daemon is called the same).
  setenv("IDROID_BUDGET", "age=400,idle=150,stuck=400,pin=0", 1);
  shm::init();
  ceiling(24, 3, 20);
  refusal();
  if (failures) return 1;
  puts("done");
  return 0;
}
