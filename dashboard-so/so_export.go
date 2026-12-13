package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"encoding/json"
	"log"
	"os"
	"runtime"
	"runtime/debug"
	"sync"
)

// soPayload is the JSON argument accepted by StartNezhaDashboard.
//
//	{"config":"data/config.yaml","db":"data/sqlite.db","workdir":".",
//	 "memlimit_mb":128,"gomaxprocs":2}
//
// All fields are optional; empty fields keep the upstream defaults
// (data/config.yaml and data/sqlite.db relative to workdir).
type soPayload struct {
	Config     string `json:"config"`
	DB         string `json:"db"`
	WorkDir    string `json:"workdir"`
	MemLimitMB int64  `json:"memlimit_mb"`
	GOMAXPROCS int    `json:"gomaxprocs"`
}

var (
	startMu      sync.Mutex
	started      bool
	dashboardErr = make(chan struct{})
)

// StartNezhaDashboard starts the dashboard in a goroutine and returns
// immediately: 0 = started, 1 = bad payload, 2 = already started.
// If the dashboard later exits, the whole host process exits with it so a
// supervisor can restart everything together.
//
//export StartNezhaDashboard
func StartNezhaDashboard(payload *C.char) C.int {
	startMu.Lock()
	defer startMu.Unlock()
	if started {
		return 2
	}

	var p soPayload
	if payload != nil {
		if s := C.GoString(payload); s != "" {
			if err := json.Unmarshal([]byte(s), &p); err != nil {
				log.Printf("NEZHA-SO>> bad payload: %v", err)
				return 1
			}
		}
	}
	if p.WorkDir != "" {
		if err := os.Chdir(p.WorkDir); err != nil {
			log.Printf("NEZHA-SO>> chdir %s: %v", p.WorkDir, err)
			return 1
		}
	}
	if p.Config == "" {
		p.Config = "data/config.yaml"
	}
	if p.DB == "" {
		p.DB = "data/sqlite.db"
	}
	if p.GOMAXPROCS > 0 {
		runtime.GOMAXPROCS(p.GOMAXPROCS)
	}
	if p.MemLimitMB > 0 {
		debug.SetMemoryLimit(p.MemLimitMB * 1024 * 1024)
	}

	dashboardCliParam.ConfigFile = p.Config
	dashboardCliParam.DatabaseLocation = p.DB
	dashboardCliParam.Version = false

	started = true
	go func() {
		runDashboard()
		log.Println("NEZHA-SO>> dashboard exited, exiting host process")
		close(dashboardErr)
		os.Exit(1)
	}()
	return 0
}

// StopNezhaDashboard exits the host process. In the single-process layout
// (dashboard + tunnel + agent in one host) stopping the dashboard means
// stopping everything; a supervisor restarts the whole process.
//
//export StopNezhaDashboard
func StopNezhaDashboard() C.int {
	os.Exit(0)
	return 0
}

// Required for -buildmode=c-shared; never called by the host.
func main() {}
