<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Standard mode

iOS without Developer options, USB or wireless debugging, ADB, Shizuku or root: what each of
them was for, what stands in its place, and what Android still does not allow.

> **State: experimental.** The process ceiling is tested on real processes. Whether iOS reaches
> the Home Screen under it, and how well it runs there, has not been confirmed yet on a phone
> or on the CI runner. See [What is tested](#what-is-tested).

## Why iDroid needed Developer options

One reason: the number of processes. Each iOS process is a Linux process that `ikernel` forks,
and a booted system has about 210. Android 12 and later look for processes an app forked itself
("phantom processes"), count them **over all apps together**, and end those beyond 32, the
oldest first. The oldest is `launchd`, so the first process too many ends iOS.

The count cannot be raised by an app. Only `device_config` (ADB), or a switch in Developer
options on Android 13 or 14 and later, turns it off. There is no permission for it.

## What standard mode does

It stays within the limit instead of lifting it.

1. **A ceiling in the kernel.** `ikernel --process-limit 24`. Every start of a guest process,
   `posix_spawn` or `fork`, first needs a place (`lock_with_room`, `kernel/proc.cpp`). With none
   free, an idle process is ended, the start waits until it is gone, and takes the place under
   the same lock. The guest never has more, not for a moment. If nothing may be ended within
   five seconds the start fails with `EAGAIN`, as it does on XNU at its own limit.
2. **A choice like jetsam's** (`kernel/budget.h`). iOS ends idle processes itself when memory
   is short, and its daemons are made for it: `launchd` keeps their Mach services and starts
   them again when somebody asks. The longest idle goes, weighed by what it costs: widgets, then
   extensions, on-demand daemons, background apps, shared services. The essential processes
   (`is_essential`) and the app in front never go. Nor does anything younger than two seconds.
3. **Jobs that stay ended** (`fwprep job -processes standard`). `launchd` restarts a `KeepAlive`
   job at once, whether or not anybody asked, which would take the next place, and so on without
   end. Only the essential jobs keep `KeepAlive`. A test holds the two lists together.

24 and not 32: the GPU's host, its shader compiler, short-lived helpers and other apps' child
processes (Termux, for instance) count too, and an app cannot see how many there are.

The app picks the mode at each boot (`Setup.processLimit`): standard where Android's limit is
on, full where Android says that it is off or the user says so under **Settings → Feedback and
diagnostics → Process mode**. `--process-limit` in `ikernel.args` overrides it, 0 for none.

### What was not done, and why

- **Hiding processes from Android** (another cgroup, children of an app zygote, which the count
  passes over). That is evading a limit of the platform's, not working within it.
- **Each iOS process in an Android service process of its own.** Android counts those as app
  processes, so this is the supported way to have more than 32. `ikernel` relies on `fork` for
  its shared memory, descriptors and address space, and would have to be rebuilt around
  processes it does not create; each would also carry an Android runtime. It is the way to go if
  24 turn out too few.

## Replaced dependencies

| Dependency | What it was for | Now |
| --- | --- | --- |
| Developer options, *Disable child process restrictions* | More than 32 processes | Standard mode. Optional, for full mode |
| ADB, `device_config max_phantom_processes` | The same on Android 12 and 13 | Standard mode. Optional, for full mode |
| USB debugging | Only for the ADB commands above | Not needed |
| Shizuku (4 libraries, a provider, a permission) | Wi-Fi scans without Android's throttling | `WifiManager` with the location permission |
| Root (`su`, `app_process` server) | The same | The same |
| Hidden framework stubs (`app/hidden-api`) | Compiling the two above | Removed |

Still there: `HiddenApiBypass`, for two cosmetic things with no public API, the colour of Night
Shift and True Tone (`ColorTransform`) and RichTap motors (`RichTapHaptics`). It needs no setting
or permission, gives no privilege, and where it fails the app goes on without the effect.

## Features

"Expected" is what the design should give; none of that column has been seen on a phone yet.

| Feature | Full mode | Standard mode, expected |
| --- | --- | --- |
| Boot, Home Screen, touch, sound, GPU | Yes | Yes. Slower boot: more starts than places |
| The app in front | Yes | Yes, never ended for room |
| Apps in the background | Kept while memory lasts | Often ended; they start afresh |
| Widgets, Live Activities, posters | Yes | Come and go, may show old content |
| Safari and apps with web views | Yes | Yes. Background tabs reload |
| Background downloads, sync, notifications from iOS apps | Yes | Unreliable |
| Location | Yes | May stop until the next start of iOS, once its daemon was ended |
| Wi-Fi list in iOS | As Android's scans | The same: four scans in two minutes |
| iPad | Yes | As the iPhone, with less tried |
| Apple Watch | Yes | Not looked at, beyond keeping its Home Screen |
| macOS | Yes | No: needs full mode, and the guide says so |
| macOS on a computer's screen | With scrcpy, which needs ADB | The same |
| Android 8 to 11 | No such limit: always full | Not used |

## What Android does not allow

- More than 32 forked processes over all apps without Developer options or ADB. If another app
  forks many, Android may still end iOS, and iDroid cannot see it coming.
- Wi-Fi scans at any rate an app likes, or the names of networks without location permission.
- Running in the background without a notification. Some makers stop apps all the same; the
  guide links to the battery setting.
- Processor, kernel, memory and GPU requirements are as before
  ([KNOWN-ISSUES.md](../KNOWN-ISSUES.md#what-a-device-needs)): no setting was ever involved.

## What is tested

| Test | Where | Result |
| --- | --- | --- |
| Choice of the process to end (`tests/host/budgettest.cpp`) | arm64 under QEMU | Passed |
| Ceiling: 80 starts by 4 processes at once, limit 24, counted from outside | arm64 under QEMU | Passed: 24 at the most, every start served |
| The same with the ceiling off by one, which has to fail | arm64 under QEMU | Failed, as it should |
| Only essential processes left: `EAGAIN` | arm64 under QEMU | Passed |
| `locktest`, `procsignaltest`, `coalitionpolicytest` | arm64 under QEMU | Passed |
| `proclifecycle` | arm64 under QEMU | Fails in the same place without the change: not judged here |
| `ikernel` builds | GCC 13, arm64 | Passed |
| Job profile (`tools/fwprep/standard_test.go`) | Go 1.24, on its own | Passed |
| All of `fwprep`'s tests | CI, Go 1.26 | Passed |
| App's Java | Type-checked against API 23 | No error that `main` does not have too |
| Translations | `check-translations.py` | Passed. Not read by native speakers |
| `ikernel` built with the NDK, host tests built, APK built | CI | Passed: 10.6 MB, without Xcode's parts (below) |
| iOS booted at 24 processes, first design (`scripts/test-standard-mode.sh`) | CI, arm64 | **Failed**: no Home Screen in 1500 s. Never more than 25 processes, but see below. The same boot without a limit: Home Screen after 49 s, 246 processes at the most |
| App on stock emulators, Android 12, 14 and 15 (`tests/android/smoke.sh`) | CI | Cancelled before it ran: no result |
| A phone with Developer options off | | **Not yet** |

The [Standard mode workflow](../.github/workflows/standard-mode.yml) runs every "not yet" above
but the last. On an arm64 Linux machine with the firmware in `work/local/root`:

```sh
scripts/test-standard-mode.sh 24    # Home Screen, and never more than the limit
scripts/test-standard-mode.sh 0     # without the limit, to compare
```

### What the first boot showed

At 24 processes the boot never reached the Home Screen, though the limit held. The log has 1,045
processes ended for room, 985 of them `xpcproxy`, and 198 starts refused. The cause is in the first
design, not in the budget: launchd starts a job by starting `xpcproxy`, which has to ask launchd
for the job before it becomes the daemon. A burst of jobs filled the free places with `xpcproxy`,
the next start found none that might be ended (an `xpcproxy` was spared for 15 seconds) and
waited five seconds *inside launchd's only thread*, so none of the `xpcproxy` could be answered:
a dozen of them were ended together after 15 seconds, and it began again.

Changes made for it, not yet confirmed by a boot: launchd waits 150 ms for a place at most and is
told EAGAIN, which it already retried in that boot; an `xpcproxy` is stuck after 8 seconds, not 15;
ikernel logs who holds the places every 20 seconds (`ikernel: budget:`), so the next failure can
be read. [standard-mode-boot.yml](../.github/workflows/standard-mode-boot.yml) boots at 24 and
28 on every push and writes the result to the branch `ci-results`.

The second boot (launchd no longer held up) failed too, at 24 and at 28 places: no Home Screen in 600
seconds, 2,300 to 2,900 processes ended for room. The processes ended were no longer `xpcproxy` but the
daemons clients ask for again as soon as they are gone (`healthd`, `profiled`, `chronod`, `audiomxd`,
`tccd`, `cameracaptured`, each 60 to 210 times), two seconds after they began, some of them busy. The
resident part is 14 processes (launchd, SpringBoard, backboardd and the essential daemons), and what
SpringBoard asks for at start does not fit in what is left. Three changes were made for it, none yet
confirmed by a boot: a process is spared for 6 seconds and ended only when it has been idle for 3; a
daemon ended twice within two minutes is not ended again (its client needs it); a start waits for as
long as that takes before it is refused. `IDROID_BUDGET="age=6000,idle=3000,stuck=8000,pin=2,window=120000"`
(milliseconds) sets them for one run of `ikernel`, and the quick workflow tries four settings at once. If
none of them gets to the Home Screen, a hard limit of this kind does not suit iOS's start, and what is
left is fewer jobs in standard mode, or Android's own way of lifting the limit.

### The APK

The workflow above builds the app, `ikernel` and `fwprep`, which is all a Linux runner does without
a Mac. It leaves out what only Xcode's SDKs build: the speaker's driver, the IPA installer, the DNS
bridge, the location daemon and the Metal bundles (`apk.yml`, job `ios`, on a runner labelled
`xcode-27`). Such an APK installs and opens, and is what the emulator test uses, but iOS in it has
no sound, no network bridge and no hardware rendering. A fork has no `xcode-27` runner, so the
complete APK is built one of two ways:

- On a Mac with Xcode 27.2, run the `scripts/build-*.sh` scripts of
  [building.md](building.md), then `IDROID_RELEASE=1 scripts/build-apk.sh`.
- Or register that Mac as a self-hosted runner with the label `xcode-27` and run `apk.yml` from the
  Actions page, choosing the branch `standard-mode`.

A build you hand on carries a name, icon and package ID of its own ([TRADEMARKS.md](../TRADEMARKS.md)).

On a phone, `ikernel.log` names each process ended for room. If one comes back again and again,
either the limit is too low or it belongs in the essential list.
