//go:build windows

package cliconfig

import (
	"errors"

	hyperve "github.com/bimacoding/hyperve/v7/client"
)

func (c *Config) handleKeepAlive(remote Remote, name string) (hyperve.InstanceServer, error) {
	return nil, errors.New("Keepalive isn't supported on Windows")
}
