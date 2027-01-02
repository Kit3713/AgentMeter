// agentmeter-terminal renders a single, display-only terminal segment.
// Every measurement and forecast comes from the installed Swift CLI.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"math"
	"os"
	"regexp"
	"strings"
	"time"
)

const maxReading = 16384

type selection struct{ Target, Preset string }
type options struct {
	selection
	Style, Plan, Window       string
	Reset, Forecast, HideIdle bool
}
type quota struct {
	Provider             *int
	Label                string
	LeftPct              *float64
	Minutes              int
	Reset, ForecastUntil int64
	Forecast             string
}
type reading struct {
	Schema                                      int
	Scope, Host, Preset, State, Source, Compact string
	ObservedAt, ValidUntil                      int64
	WaitingComplete                             bool
	Waiting, Busy, Expired                      *int
	Quotas                                      []quota
}
type segment struct{ State, Text string }

var nickname = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)
var input = regexp.MustCompile(`^[a-zA-Z0-9@_-]{1,32}$`)
var identity = regexp.MustCompile(`(?i)[a-f0-9]{32}`)
var allowed = regexp.MustCompile(`^[a-zA-Z0-9 .:,+_·≈%/<>-]+$`)
var private = regexp.MustCompile(`[<>](?:[^0-9]|$)`)
var fraction = regexp.MustCompile(`[0-9]+/[0-9]+ reporting`)
var knownSlash = strings.NewReplacer("Claude/GPT", "plan", "B/s", "rate", "pp/h", "pace")
var plans = map[string]int{"first": -1, "codex": 0, "claude": 1, "antigravity": 2, "ag-claude": 3}
var windows = map[string]int{"first": 0, "5h": 300, "7d": 10080}

func (s selection) valid() bool {
	switch s.Preset {
	case "attention", "quota", "build", "local", "fleet":
		return s.Target == "@local" || s.Target == "@fleet" || (nickname.MatchString(s.Target) && !identity.MatchString(s.Target))
	}
	return false
}

func (s selection) host() (string, string) {
	switch s.Target {
	case "@local":
		return "Local", "local"
	case "@fleet":
		return "Fleet", "fleet"
	default:
		return s.Target, "machine"
	}
}

func (o options) valid() bool {
	_, planOK := plans[o.Plan]
	_, windowOK := windows[o.Window]
	if !o.selection.valid() || !planOK || !windowOK {
		return false
	}
	if o.Preset != "quota" && (o.Plan != "first" || o.Window != "first" || o.Reset || o.Forecast) {
		return false
	}
	switch o.Style {
	case "plain", "icons", "ansi", "status":
		return true
	}
	return false
}

func safe(value string) bool {
	return len(value) <= 160 && strings.TrimSpace(value) != "" && allowed.MatchString(value) &&
		!identity.MatchString(value) && !private.MatchString(value) &&
		!strings.Contains(knownSlash.Replace(fraction.ReplaceAllString(value, "count")), "/")
}

// Keep only the terminal fields on the socket, even if later CLI builds add
// fields. A denied or stale packet cannot carry an earlier summary or plan.
func (s selection) project(line []byte, now int64) []byte {
	var r reading
	_, scope := s.host()
	if len(line) > maxReading || json.Unmarshal(line, &r) != nil || r.Schema != 1 ||
		r.Source != "cached" || r.Scope != scope || r.Preset != s.Preset ||
		strings.ToLower(r.Host) != s.Target || r.ObservedAt > now+10 || len(r.Quotas) > 32 {
		return nil
	}
	switch r.State {
	case "fresh", "partial":
		if r.ValidUntil <= now {
			r.State = "stale"
		}
	case "stale", "denied":
	default:
		return nil
	}
	if r.State == "denied" || r.State == "stale" {
		r = reading{Schema: 1, Source: "cached", Scope: scope, Host: s.Target, Preset: s.Preset, State: r.State, ObservedAt: r.ObservedAt}
	} else {
		if !safe(r.Compact) {
			return nil
		}
		if s.Preset != "quota" {
			r.Quotas = nil
		}
		for i := range r.Quotas {
			q := &r.Quotas[i]
			if !safe(q.Label) {
				return nil
			}
			if q.ForecastUntil <= now || !safe(q.Forecast) {
				q.Forecast = ""
			}
		}
	}
	data, err := json.Marshal(r)
	if err != nil || len(data) > maxReading {
		return nil
	}
	return data
}

func (o options) plan(rows []quota, now int64) string {
	for _, q := range rows {
		if q.LeftPct == nil || *q.LeftPct < 0 || *q.LeftPct > 100 || !safe(q.Label) || q.Reset <= now {
			continue
		}
		if q.Minutes != 300 && q.Minutes != 10080 {
			continue
		}
		if o.Plan != "first" && (q.Provider == nil || plans[o.Plan] != *q.Provider) {
			continue
		}
		if o.Window != "first" && windows[o.Window] != q.Minutes {
			continue
		}
		duration := "5h"
		if q.Minutes == 10080 {
			duration = "7d"
		}
		left := *q.LeftPct
		percent := fmt.Sprintf("%.0f%%", math.Round(left))
		if left > 0 && left < 1 {
			percent = "<1%"
		}
		if left > 99 && left < 100 {
			percent = ">99%"
		}
		text := q.Label + " " + duration + " " + percent + " left"
		if o.Forecast && q.ForecastUntil > now && safe(q.Forecast) {
			text += " · " + q.Forecast
		}
		if o.Reset && q.Reset <= 4102444800 {
			text += " · reset " + time.Unix(q.Reset, 0).Format("Mon 15:04")
		}
		return text
	}
	return "No current plan"
}

func zero(n *int) bool { return n != nil && *n == 0 }

func (o options) render(data []byte, now int64) segment {
	name, scope := o.host()
	prefix := "AM " + name + " · cached"
	missing := segment{"unavailable", prefix + " · unavailable"}
	if string(data) == "loading" {
		return segment{"loading", prefix + " · reading"}
	}
	var r reading
	if len(data) > maxReading || json.Unmarshal(data, &r) != nil || r.Schema != 1 ||
		r.Scope != scope || r.Source != "cached" || r.Preset != o.Preset || len(r.Quotas) > 32 {
		return missing
	}
	if r.State == "denied" {
		return segment{"denied", prefix + " · access denied"}
	}
	if strings.ToLower(r.Host) != o.Target || r.ObservedAt > now+10 {
		return missing
	}
	if r.ObservedAt > 0 {
		prefix += fmt.Sprintf(" %ds", max(int64(0), now-r.ObservedAt))
	} else {
		prefix += " age unknown"
	}
	switch r.State {
	case "stale", "fresh", "partial":
	default:
		return missing
	}
	if r.State == "stale" || r.ValidUntil <= now {
		return segment{"stale", prefix + " · expired"}
	}
	if !safe(r.Compact) {
		return missing
	}
	if o.HideIdle && r.State == "fresh" && r.WaitingComplete && zero(r.Waiting) && zero(r.Busy) && zero(r.Expired) {
		return segment{"idle", ""}
	}
	state := "fresh"
	if r.State == "partial" {
		prefix += " · partial"
		state = "partial"
	}
	if (r.Waiting != nil && *r.Waiting > 0) || (r.Expired != nil && *r.Expired > 0) {
		state = "attention"
	}
	body := r.Compact
	if o.Preset == "quota" {
		body = o.plan(r.Quotas, now)
	}
	return segment{state, prefix + " · " + body}
}

func (s segment) format(style string) string {
	if style == "status" {
		return s.State + " " + s.Text
	}
	if s.Text == "" {
		return ""
	}
	mark, color := "●", "36"
	switch s.State {
	case "partial", "attention":
		mark, color = "◐", "33"
	case "denied", "stale", "unavailable":
		mark, color = "!", "31"
	case "loading":
		mark, color = "…", "37"
	}
	switch style {
	case "icons":
		return mark + " " + s.Text
	case "ansi":
		return "\033[" + color + "m" + mark + " " + s.Text + "\033[0m"
	default:
		return s.Text
	}
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "_relay" {
		serve()
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "--stop" {
		request("stop", false)
		return
	}
	var o options
	flags := flag.NewFlagSet("agentmeter-terminal", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	flags.StringVar(&o.Target, "target", "@local", "@local, @fleet or nickname")
	flags.StringVar(&o.Preset, "preset", "attention", "attention, quota, build, local or fleet")
	flags.StringVar(&o.Style, "style", "plain", "plain, icons, ansi or status")
	flags.StringVar(&o.Plan, "plan", "first", "first, codex, claude, antigravity or ag-claude")
	flags.StringVar(&o.Window, "window", "first", "first, 5h or 7d")
	flags.BoolVar(&o.Reset, "reset", false, "show reset in quota view")
	flags.BoolVar(&o.Forecast, "forecast", false, "show an available forecast in quota view")
	flags.BoolVar(&o.HideIdle, "hide-idle", false, "hide only if fully idle")
	if len(os.Args) == 2 && os.Args[1] == "--help" {
		flags.SetOutput(os.Stdout)
		fmt.Println("agentmeter-terminal [options] or --stop")
		flags.PrintDefaults()
		return
	}
	err := flags.Parse(os.Args[1:])
	if input.MatchString(o.Target) {
		o.Target = strings.ToLower(o.Target)
	}
	if err != nil || flags.NArg() != 0 || !o.valid() {
		fmt.Println("AM · check settings")
		os.Exit(2)
	}
	data := request(o.Target+" "+o.Preset, true)
	line := o.render(data, time.Now().Unix()).format(o.Style)
	if line != "" {
		fmt.Println(line)
	}
}
