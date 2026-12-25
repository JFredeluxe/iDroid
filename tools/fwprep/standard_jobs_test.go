// SPDX-License-Identifier: GPL-3.0-or-later

package main

import "testing"

func TestStandardKeepJobs(t *testing.T) {
	doc := func() map[string]any {
		return map[string]any{
			"LaunchDaemons": map[string]any{
				"a": map[string]any{"Program": "/usr/libexec/backboardd"},
				"b": map[string]any{"ProgramArguments": []any{"/x/tccd", "-v"}},
				"c": map[string]any{"Program": "/usr/libexec/healthd"},
			},
			"AppExtensions": map[string]any{"w": map[string]any{}},
		}
	}
	for _, c := range []struct {
		spec string
		want string
		ext  int
	}{
		{"", "abc", 1}, {"core", "a", 1}, {"shell", "ab", 1},
		{"core,+healthd", "ac", 1}, {"shell,-tccd,noappex", "a", 0},
	} {
		d := doc()
		standardKeepJobs(d, c.spec)
		got := ""
		for _, k := range []string{"a", "b", "c"} {
			if _, ok := d["LaunchDaemons"].(map[string]any)[k]; ok {
				got += k
			}
		}
		if got != c.want || len(d["AppExtensions"].(map[string]any)) != c.ext {
			t.Errorf("%q: jobs %s, extensions %d", c.spec, got, len(d["AppExtensions"].(map[string]any)))
		}
	}
}
