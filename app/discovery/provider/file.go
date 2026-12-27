package provider

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"os"
	"regexp"
	"sort"
	"sync/atomic"
	"time"

	log "github.com/go-pkgz/lgr"
	"gopkg.in/yaml.v3"

	"github.com/umputun/reproxy/app/discovery"
)

// File implements file-based provider, defined with yaml file
type File struct {
	FileName      string
	CheckInterval time.Duration
	Delay         time.Duration

	// set by a failed List, which drops file routes from the reload, to the modification
	// time of the config it read, or to zero if it could not read the file; cleared by a good List
	failedModif atomic.Pointer[time.Time]
}

// Events returns channel updating on file change only
func (d *File) Events(ctx context.Context) <-chan discovery.ProviderID {
	res := make(chan discovery.ProviderID)

	// no need to queue multiple events
	trySubmit := func(ch chan discovery.ProviderID) bool {
		select {
		case ch <- discovery.PIFile:
			return true
		default:
			return false
		}
	}

	// check once if config file in place and it is file for real and not a directory
	fi, err := os.Stat(d.FileName)
	if err != nil {
		log.Printf("[WARN] configuration file %s not found", d.FileName)
	}
	if err == nil && fi.IsDir() {
		log.Printf("[WARN] %s is directory but configuration file expected", d.FileName)
	}

	go func() {
		tk := time.NewTicker(d.CheckInterval)
		lastModif := time.Time{}   // last modification time delivered downstream
		var pendingModif time.Time // newest observed but not-yet-delivered modification time
		var pendingSince time.Time // host-clock time pendingModif was first observed
		for {
			select {
			case <-tk.C:
				fi, err := os.Stat(d.FileName)
				if err != nil {
					continue
				}
				if d.needsRetry(lastModif) {
					lastModif = time.Time{} // deliver the file again, even with the same time
				}
				modif := fi.ModTime()
				if modif.Equal(lastModif) {
					continue // already delivered this modification
				}
				// debounce on the host clock measured from when a new modification time is first
				// observed, not from the file mtime's age. a change is delivered once its mtime has
				// held steady for the delay period; a newly observed mtime restarts the timer. this
				// coalesces rapid writes and uses a single clock throughout, so it is immune to
				// filesystem/host clock skew (future- or past-dated mtimes neither stall nor bypass).
				if !modif.Equal(pendingModif) {
					pendingModif = modif
					pendingSince = time.Now()
					continue
				}
				if time.Since(pendingSince) < d.Delay {
					continue
				}
				log.Printf("[DEBUG] file %s changed, %s -> %s", d.FileName,
					lastModif.Format(time.RFC3339Nano), modif.Format(time.RFC3339Nano))
				if trySubmit(res) {
					lastModif = modif
				}
			case <-ctx.Done():
				close(res)
				tk.Stop()
				return
			}
		}
	}()
	return res
}

// needsRetry reports, once per failed List, that it did not see the delivered config and the file can be read now.
// An invalid config that was delivered is not retried, as this would keep reloading all providers.
func (d *File) needsRetry(delivered time.Time) bool {
	failed := d.failedModif.Load()
	if failed == nil {
		return false
	}
	retry := !failed.Equal(delivered)
	if retry {
		if _, err := os.ReadFile(d.FileName); err != nil && failed == nil {
			return false // still unreadable, check again on the next tick
		}
	}
	d.failedModif.CompareAndSwap(failed, nil)
	return retry
}

// List all src dst pairs
func (d *File) List() (res []discovery.URLMapper, err error) {
	var modif time.Time
	defer func() {
		if err != nil {
			d.failedModif.Store(&modif)
			return
		}
		d.failedModif.Store(nil)
	}()

	var fileConf map[string][]struct {
		SourceRoute         string `yaml:"route"`
		Dest                string `yaml:"dest"`
		Ping                string `yaml:"ping"`
		AssetsEnabled       bool   `yaml:"assets"`
		AssetsSPA           bool   `yaml:"spa"`
		KeepHost            *bool  `yaml:"keep-host,omitempty"`
		ForwardHealthChecks bool   `yaml:"forward-health-checks"`
		OnlyFrom            string `yaml:"remote"`
		Auth                string `yaml:"auth"`
		Timeout             string `yaml:"timeout"`
		Throttle            int    `yaml:"throttle"`
	}
	fh, err := os.Open(d.FileName)
	if err != nil {
		return nil, fmt.Errorf("can't open %s: %w", d.FileName, err)
	}
	defer fh.Close() //nolint gosec

	data, err := io.ReadAll(fh)
	if err != nil {
		return nil, fmt.Errorf("can't read %s: %w", d.FileName, err)
	}
	if fi, e := fh.Stat(); e == nil {
		modif = fi.ModTime()
	}

	if err = yaml.NewDecoder(bytes.NewReader(data)).Decode(&fileConf); err != nil {
		return nil, fmt.Errorf("can't parse %s: %w", d.FileName, err)
	}
	log.Printf("[DEBUG] file provider %+v", res)

	for srv, fl := range fileConf {
		for _, f := range fl {
			rx, e := regexp.Compile(f.SourceRoute)
			if e != nil {
				return nil, fmt.Errorf("can't parse regex %s: %w", f.SourceRoute, e)
			}
			if srv == "default" {
				srv = "*"
			}
			var timeout time.Duration
			if f.Timeout != "" {
				dur, perr := time.ParseDuration(f.Timeout)
				if perr != nil {
					return nil, fmt.Errorf("can't parse timeout %s: %w", f.Timeout, perr)
				}
				if dur < 0 {
					return nil, fmt.Errorf("timeout must be non-negative, got %s", f.Timeout)
				}
				timeout = dur
			}
			if f.Throttle < 0 {
				return nil, fmt.Errorf("throttle must be non-negative, got %d", f.Throttle)
			}
			mapper := discovery.URLMapper{
				Server:              srv,
				SrcMatch:            *rx,
				Dst:                 f.Dest,
				PingURL:             f.Ping,
				KeepHost:            f.KeepHost,
				ForwardHealthChecks: f.ForwardHealthChecks,
				ProviderID:          discovery.PIFile,
				MatchType:           discovery.MTProxy,
				OnlyFromIPs:         discovery.ParseOnlyFrom(f.OnlyFrom),
				AuthUsers:           discovery.ParseAuth(f.Auth),
				Timeout:             timeout,
				Throttle:            f.Throttle,
			}
			if f.AssetsEnabled || f.AssetsSPA {
				mapper.MatchType = discovery.MTStatic
				mapper.AssetsSPA = f.AssetsSPA
			}
			res = append(res, mapper)
		}
	}
	// stable to keep each server's routes in their config order
	sort.SliceStable(res, func(i, j int) bool {
		return len(res[i].Server) > len(res[j].Server)
	})

	if err = fh.Close(); err != nil {
		return res, fmt.Errorf("failed to close file: %w", err)
	}
	return res, nil
}
