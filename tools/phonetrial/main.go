// SPDX-License-Identifier: GPL-3.0-or-later

// Command phonetrial stands in for libfwprep.so in a test APK (scripts/build-phone-trial.sh), to try
// sets of launchd jobs on a phone without building the whole app: it runs the APK's own fwprep, which
// is libfwprep0.so there, and after `fwprep job -processes standard`, which the app runs before each
// boot, leaves only the jobs of one set (tools/fwprep/standard_jobs.go). Each boot takes the next set.
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"github.com/blacktop/go-plist"
)

// The most promising first.
var trials = []string{"ui,noappex", "shell,noappex", "core,noappex", "ui", "shell"}

func value(args []string, name string) string {
	for i := 0; i+1 < len(args); i++ {
		if args[i] == name {
			return args[i+1]
		}
	}
	return ""
}

func jobProgram(job map[string]any) string {
	if p, ok := job["Program"].(string); ok && p != "" {
		return p
	}
	if a, ok := job["ProgramArguments"].([]any); ok && len(a) > 0 {
		p, _ := a[0].(string)
		return p
	}
	return ""
}

func replace(file string, data []byte) error {
	tmp := file + ".trial"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, file)
}

func trim(xpc, spec string) error {
	cache := filepath.Join(xpc, "launchd.plist")
	raw, err := os.ReadFile(cache)
	if err != nil {
		return err
	}
	var doc map[string]any
	if _, err := plist.Unmarshal(raw, &doc); err != nil {
		return err
	}
	before, _ := doc["LaunchDaemons"].(map[string]any)
	had := len(before)
	standardKeepJobs(doc, spec)
	after, _ := doc["LaunchDaemons"].(map[string]any)
	if len(after) == 0 {
		return errors.New("no job would be left")
	}
	out, err := plist.Marshal(doc, plist.BinaryFormat)
	if err != nil {
		return err
	}
	if err := replace(cache, out); err != nil {
		return err
	}
	sum := sha256.Sum256(out)
	if err := replace(filepath.Join(xpc, ".launchd.sha256"), []byte(hex.EncodeToString(sum[:])+"\n")); err != nil {
		return err
	}
	var names []string
	for _, j := range after {
		if job, ok := j.(map[string]any); ok {
			names = append(names, path.Base(jobProgram(job)))
		}
	}
	fmt.Printf("trial: %d of %d jobs stay: %s\n", len(after), had, strings.Join(names, " "))
	return nil
}

func main() {
	self, err := os.Executable()
	if err != nil {
		fmt.Fprintln(os.Stderr, "trial:", err)
		os.Exit(1)
	}
	real := filepath.Join(filepath.Dir(self), "libfwprep0.so")
	args := os.Args[1:]
	root := value(args, "-root")
	if len(args) == 0 || args[0] != "job" || root == "" || value(args, "-processes") != "standard" {
		err := syscall.Exec(real, append([]string{real}, args...), os.Environ())
		fmt.Fprintln(os.Stderr, "trial:", err)
		os.Exit(1)
	}
	xpc := filepath.Join(root, "System/Library/xpc")
	// The real one makes the cache again from the firmware's: the last trial's is not a source.
	if _, err := os.Stat(filepath.Join(xpc, "launchd.plist.orig")); err == nil {
		os.Remove(filepath.Join(xpc, ".launchd.pruned"))
	}
	cmd := exec.Command(real, args...)
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "trial: fwprep job:", err)
		var ended *exec.ExitError
		if errors.As(err, &ended) {
			os.Exit(ended.ExitCode())
		}
		os.Exit(1)
	}
	counter := filepath.Join(filepath.Dir(root), "standard-trial")
	b, _ := os.ReadFile(counter)
	n, _ := strconv.Atoi(strings.TrimSpace(string(b)))
	if n < 0 {
		n = 0
	}
	if err := os.WriteFile(counter, []byte(strconv.Itoa(n+1)), 0o600); err != nil {
		fmt.Fprintln(os.Stderr, "trial:", err)
	}
	spec := trials[n%len(trials)]
	fmt.Printf("trial: boot %d, set %d of %d (%s)\n", n+1, n%len(trials)+1, len(trials), spec)
	if err := trim(xpc, spec); err != nil {
		fmt.Fprintln(os.Stderr, "trial: the jobs are as fwprep left them:", err)
	}
}
