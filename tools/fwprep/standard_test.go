// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// A job ikernel may end must not be KeepAlive, and one it never ends must be started again
// when it crashes: the two lists are one list.
func TestStandardEssentialsMatchKernel(t *testing.T) {
	dir := os.Getenv("IDROID_KERNEL_DIR") // with-apfs.sh runs the tests in a copy, away from it
	if dir == "" {
		dir = "../../kernel"
	}
	src, err := os.ReadFile(filepath.Join(dir, "budget.h"))
	if os.IsNotExist(err) && os.Getenv("IDROID_KERNEL_DIR") == "" {
		t.Skip("no kernel/ beside this copy: set IDROID_KERNEL_DIR")
	}
	if err != nil {
		t.Fatal(err)
	}
	_, body, ok := strings.Cut(string(src), "inline bool is_essential(")
	if !ok {
		t.Fatal("no is_essential in kernel/budget.h")
	}
	body, _, _ = strings.Cut(body, "};")
	kernel := map[string]bool{}
	for _, m := range regexp.MustCompile(`"([^"]+)"`).FindAllStringSubmatch(body, -1) {
		kernel[m[1]] = true
	}
	delete(kernel, "launchd") // has no job: it is the first process
	for label, program := range standardEssentialLabels {
		if !kernel[program] {
			t.Errorf("%s keeps KeepAlive, but ikernel may end %s", label, program)
		}
		delete(kernel, program)
	}
	for program := range kernel {
		t.Errorf("ikernel never ends %s, but no job of its keeps KeepAlive", program)
	}
}

func TestStandardLaunchdDoc(t *testing.T) {
	job := func(label string) map[string]any {
		return map[string]any{"Label": label, "RunAtLoad": true, "KeepAlive": true,
			"MachServices": map[string]any{label: true}}
	}
	lds := map[string]any{
		"a": job("com.apple.backboardd"),
		"b": job("com.apple.bluetoothd"),
		"c": job("dev.idroid.installd"),
		"d": "not a job",
	}
	standardLaunchdDoc(map[string]any{"LaunchDaemons": lds})
	for key, want := range map[string]bool{"a": true, "b": false, "c": true} {
		j := lds[key].(map[string]any)
		if _, has := j["KeepAlive"]; has != want {
			t.Errorf("%s: KeepAlive = %t, want %t", j["Label"], has, want)
		}
		if j["RunAtLoad"] != true || j["MachServices"] == nil {
			t.Errorf("%s lost more than KeepAlive: %v", j["Label"], j)
		}
	}
	standardLaunchdDoc(map[string]any{}) // no jobs: nothing to do
}

func TestStandardModeMarker(t *testing.T) {
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "System/Library/xpc"), 0o755); err != nil {
		t.Fatal(err)
	}
	if standardMode(root) {
		t.Fatal("a new root is in standard mode")
	}
	for _, on := range []bool{false, true, true, false, false} {
		if err := setStandardMode(root, on); err != nil {
			t.Fatal(err)
		}
		if standardMode(root) != on {
			t.Fatalf("standardMode = %t after setting %t", !on, on)
		}
	}
	if err := setStandardMode(t.TempDir(), true); err == nil {
		t.Error("no error for a root without a job cache's directory")
	}
}
