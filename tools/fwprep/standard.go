// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
)

// Standard mode: iOS within Android's limit of child processes (docs/standard-mode.md).
// ikernel --process-limit ends idle daemons to make room for others, and launchd starts each
// again when a client asks for its service. A KeepAlive job it starts again at once, whether
// or not anybody asked, which would cost another one its place, and so on without end: here
// only the processes ikernel never ends keep theirs.

// standardEssentialLabels are the jobs whose programs kernel/budget.h's is_essential names.
// The two must agree (standard_test.go reads that file).
var standardEssentialLabels = map[string]string{
	"com.apple.SpringBoard":                "SpringBoard",
	"com.apple.Carousel":                   "Carousel", // a watch's SpringBoard
	"com.apple.backboardd":                 "backboardd",
	"com.apple.runningboardd":              "runningboardd",
	"com.apple.notifyd":                    "notifyd",
	"com.apple.configd":                    "configd",
	"com.apple.logd":                       "logd",
	"com.apple.cfprefsd.xpc.daemon.system": "cfprefsd",
	"com.apple.lsd":                        "lsd",
	"com.apple.containermanagerd":          "containermanagerd",
	"com.apple.mobile.usermanagerd":        "usermanagerd",
	"com.apple.securityd":                  "securityd",
	"com.apple.mobile.keybagd":             "keybagd",
	"com.apple.MobileFileIntegrity":        "MobileFileIntegrity",
	"dev.idroid.installd":                  "idroid-installd",
	"dev.idroid.dns":                       "idroid-dns",
}

// standardLaunchdDoc takes KeepAlive from every job ikernel may end. RunAtLoad stays: started
// once with the system, such a daemon has done its part when its place is needed.
func standardLaunchdDoc(doc map[string]any) {
	lds, ok := doc["LaunchDaemons"].(map[string]any)
	if !ok {
		return
	}
	for _, rawJob := range lds {
		job, ok := rawJob.(map[string]any)
		if !ok {
			continue
		}
		label, _ := job["Label"].(string)
		if _, essential := standardEssentialLabels[label]; !essential {
			delete(job, "KeepAlive")
		}
	}
}

// The mode is the root's: whatever makes its job cache again makes it for the same mode.
func standardMarker(root string) string {
	return filepath.Join(root, "System/Library/xpc/.launchd.standard")
}

func standardMode(root string) bool {
	_, err := os.Stat(standardMarker(root))
	return err == nil
}

func setStandardMode(root string, on bool) error {
	var err error
	if on {
		err = os.WriteFile(standardMarker(root), nil, 0o644)
	} else if err = os.Remove(standardMarker(root)); errors.Is(err, fs.ErrNotExist) {
		err = nil
	}
	if err != nil {
		return fmt.Errorf("set the process mode: %w", err)
	}
	return nil
}
