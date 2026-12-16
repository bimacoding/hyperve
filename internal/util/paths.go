package util

import (
	"os"
	"path/filepath"

	"github.com/bimacoding/hyperve/v7/shared/util"
)

// CachePath returns the directory that HyperVE should its cache under. If HYPERVE_DIR is
// set, this path is $HYPERVE_DIR/cache, otherwise it is /var/cache/hyperve.
func CachePath(path ...string) string {
	varDir := os.Getenv("HYPERVE_DIR")
	logDir := "/var/cache/hyperve"
	if varDir != "" {
		logDir = filepath.Join(varDir, "cache")
	}

	items := []string{logDir}
	items = append(items, path...)
	return filepath.Join(items...)
}

// LogPath returns the directory that HyperVE should put logs under. If HYPERVE_DIR is
// set, this path is $HYPERVE_DIR/logs, otherwise it is either /var/lib/hyperve/logs (if it exists) or /var/log/hyperve.
func LogPath(path ...string) string {
	// Default log path is /var/log/hyperve/.
	logDir := "/var/log/hyperve"

	// If a folder exists under VarPath or if HYPERVE_DIR was explicitly set, use that.
	if util.PathExists(VarPath("logs")) || os.Getenv("HYPERVE_DIR") != "" {
		logDir = VarPath("logs")
	}

	items := []string{logDir}
	items = append(items, path...)
	return filepath.Join(items...)
}

// RunPath returns the directory that HyperVE should put runtime data under.
// If HYPERVE_DIR is set, this path is $HYPERVE_DIR/run, otherwise it is /run/hyperve.
func RunPath(path ...string) string {
	varDir := os.Getenv("HYPERVE_DIR")
	runDir := "/run/hyperve"
	if varDir != "" {
		runDir = filepath.Join(varDir, "run")
	}

	items := []string{runDir}
	items = append(items, path...)
	return filepath.Join(items...)
}

// VarPath returns the provided path elements joined by a slash and
// appended to the end of $HYPERVE_DIR, which defaults to /var/lib/hyperve.
func VarPath(path ...string) string {
	varDir := os.Getenv("HYPERVE_DIR")
	if varDir == "" {
		varDir = "/var/lib/hyperve"
	}

	items := []string{varDir}
	items = append(items, path...)
	return filepath.Join(items...)
}

// IsDir returns true if the given path is a directory.
func IsDir(name string) bool {
	stat, err := os.Stat(name)
	if err != nil {
		return false
	}

	return stat.IsDir()
}

// IsUnixSocket returns true if the given path is either a Unix socket
// or a symbolic link pointing at a Unix socket.
func IsUnixSocket(path string) bool {
	stat, err := os.Stat(path)
	if err != nil {
		return false
	}

	return (stat.Mode() & os.ModeSocket) == os.ModeSocket
}
