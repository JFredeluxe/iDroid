// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"os"
	"path"
	"strings"
)

// Fewer jobs instead of a limit alone (docs/standard-mode.md). A job that is not registered has no
// Mach services: a client that asks for one is told at once that there is none, where a job ended
// for room is started again by whoever asked. Programs, by name: what the root's jobs run.

// standardShellPrograms are what SpringBoard and the boot ask for besides the essential ones.
var standardShellPrograms = []string{
	"tccd", "profiled", "nanoregistryd", "nanoregistrylaunchd", "distnoted", "fontservicesd",
	"iconservicesagent", "installd", "mobile_installation_proxy", "containermanagerd_system", "dasd",
}

// standardUIPrograms are the services behind what the Home Screen and the Lock Screen show.
var standardUIPrograms = []string{
	"usernotificationsd", "donotdisturbd", "chronod", "systemstatusd", "audiomxd", "mediaremoted",
	"trustd", "UserEventAgent", "powerd", "accountsd", "mobileassetd", "MobileGestaltHelper",
}

// standardJobSet reads IDROID_STANDARD_JOBS: core, shell or ui, then any of +program, -program and
// noappex, with commas. Not ok where it is empty: every job stays, as without it.
func standardJobSet(spec string) (keep map[string]bool, appex, ok bool) {
	appex = true
	if spec == "" {
		return nil, appex, false
	}
	keep = map[string]bool{}
	add := func(names []string) {
		for _, n := range names {
			keep[n] = true
		}
	}
	for _, n := range standardEssentialLabels {
		keep[n] = true
	}
	for _, item := range strings.Split(spec, ",") {
		switch {
		case item == "shell":
			add(standardShellPrograms)
		case item == "ui":
			add(standardShellPrograms)
			add(standardUIPrograms)
		case item == "noappex":
			appex = false
		case strings.HasPrefix(item, "+"):
			keep[item[1:]] = true
		case strings.HasPrefix(item, "-"):
			delete(keep, item[1:])
		}
	}
	return keep, appex, true
}

func standardJobSpec() string { return os.Getenv("IDROID_STANDARD_JOBS") }

// standardKeepJobs removes every job whose program is not in the set.
func standardKeepJobs(doc map[string]any, spec string) {
	keep, appex, ok := standardJobSet(spec)
	if !ok {
		return
	}
	if lds, ok := doc["LaunchDaemons"].(map[string]any); ok {
		for key, raw := range lds {
			if job, ok := raw.(map[string]any); ok && !keep[path.Base(jobProgram(job))] {
				delete(lds, key)
			}
		}
	}
	if !appex {
		if table, ok := doc["AppExtensions"].(map[string]any); ok {
			clear(table)
		}
	}
}
