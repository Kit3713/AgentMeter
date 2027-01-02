package main

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func testOptions() options {
	return options{selection: selection{"builder", "quota"}, Plan: "first", Window: "first", Style: "plain", Forecast: true}
}

func TestSelection(t *testing.T) {
	for _, name := range []string{"-h", "builder\n", "b 1", "b;exit", "$x", "../../dir", "id:123", "@all", "", strings.Repeat("a", 32), strings.Repeat("g", 33)} {
		s := selection{name, "attention"}
		if s.valid() {
			t.Fatalf("accepted invalid selection %q", name)
		}
	}
	for _, name := range []string{"builder-01", "@fleet", "@local", "a_2"} {
		s := selection{name, "local"}
		if !s.valid() {
			t.Fatal("rejected valid selection")
		}
	}
	o := testOptions()
	if !o.valid() {
		t.Fatal("valid defaults")
	}
	o.Preset = "local"
	if o.valid() {
		t.Fatal("using a quota forecast with a different view")
	}
	for _, message := range []string{"$HOME", "\x1b]8;;x", "AM\rbad", "<i>", "#!/bin", "%{x}", "/tmp/private", "folder/name", "C:\\private", "a@example.com", strings.Repeat("A", 32)} {
		if safe(message) {
			t.Fatal("terminal control or path accepted")
		}
	}
	for _, message := range []string{"1/3 reporting", "<0.1 W", "AG Claude/GPT 7d >99% left", "≈2m left", "30 MB/s AI writes", "Budget 0.5 pp/h"} {
		if !safe(message) {
			t.Fatalf("rejected legitimate text %s", message)
		}
	}
}

func TestSocketProjection(t *testing.T) {
	o := testOptions()
	packet := `{"schema":1,"scope":"machine","host":"builder","preset":"quota","state":"fresh","source":"cached","compact":"2 waiting","validUntil":140,"unknown":"unrelated","metrics":[{"text":"other"}]}`
	data := string(o.project([]byte(packet), 120))
	if !strings.Contains(data, "2 waiting") || strings.Contains(data, "unrelated") || strings.Contains(data, "other") {
		t.Fatal(data)
	}
	for _, state := range []string{"denied", "stale"} {
		data = string(o.project([]byte(strings.Replace(packet, "fresh", state, 1)), 120))
		if !strings.Contains(data, state) || strings.Contains(data, "waiting") {
			t.Fatal(data)
		}
	}
}

func TestPresentation(t *testing.T) {
	o := testOptions()
	n := 3
	zero := 0
	left := 32.0
	r := reading{Schema: 1, Scope: "machine", Host: "builder", Preset: "quota", State: "partial", Source: "cached",
		ObservedAt: 100, ValidUntil: 140, Compact: "AG Claude/GPT 5h 32% left", Quotas: []quota{
			{Provider: &n, Label: "AG Claude/GPT", LeftPct: &left, Minutes: 300, Reset: 200, ForecastUntil: 115, Forecast: "≈2m left"},
		}}
	render := func(now int64) segment {
		b, _ := json.Marshal(r)
		return o.render(b, now)
	}
	if s := render(112); s.Text != "AM builder · cached 12s · partial · AG Claude/GPT 5h 32% left · ≈2m left" {
		t.Fatal(s)
	}
	if strings.Contains(render(115).Text, "≈") {
		t.Fatal("expired forecast")
	}
	if render(140).State != "stale" || strings.Contains(render(140).Text, "32%") {
		t.Fatal("expired measurement")
	}
	if strings.Contains(render(112).format("plain"), "\033") || !strings.Contains(render(112).format("ansi"), "\033[0m") {
		t.Fatal("ANSI opt-in")
	}
	o.Plan = "codex"
	if strings.Contains(render(112).Text, "32%") {
		t.Fatal("wrong plan")
	}
	o.Plan = "ag-claude"
	o.Window = "7d"
	if strings.Contains(render(112).Text, "32%") {
		t.Fatal("wrong window")
	}
	o.Window = "5h"
	left = 0.1
	if !strings.Contains(render(112).Text, "<1%") {
		t.Fatal("fractional balance")
	}
	for _, state := range []string{"denied", "unavailable", "stale", "future"} {
		r.State = state
		if strings.Contains(render(112).Text, "%") {
			t.Fatalf("old data retained on %s", state)
		}
	}
	r.State = "fresh"
	r.Waiting, r.Busy, r.Expired = &zero, &zero, &zero
	o.HideIdle = true
	if render(112).Text == "" {
		t.Fatal("partial wait reporting hidden")
	}
	r.WaitingComplete = true
	if render(112).Text != "" {
		t.Fatal("idle hiding")
	}
	r.State = "partial"
	if render(112).Text == "" {
		t.Fatal("partial coverage hidden")
	}
	r.Host = "another"
	if render(112).State != "unavailable" {
		t.Fatal("mismatched source")
	}
	if o.render(make([]byte, maxReading+1), 113).State != "unavailable" {
		t.Fatal("unbounded")
	}
}

func TestCleanup(t *testing.T) {
	now := time.Now()
	for _, s := range []*source{
		{lastUse: now, started: now.Add(-9 * time.Second)},
		{lastUse: now.Add(-61 * time.Second), received: now},
		{lastUse: now, received: now.Add(-40 * time.Second)},
		{lastUse: now, received: now.Add(-16 * time.Second), ended: true},
	} {
		stopped := false
		s.cancel = func() { stopped = true }
		all := subscriptions{selection{"@fleet", "attention"}: s}
		all.trim(now)
		if !stopped || len(all) != 0 {
			t.Fatal("old subscription leaked")
		}
	}
}
