package hyperveos

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"

	"github.com/bimacoding/hyperve/v7/shared/api"
	"github.com/bimacoding/hyperve/v7/shared/logger"
)

// Client represents an HyperVEOS API client.
type Client struct {
	http *http.Client
}

// NewClient instantiates a new HyperVEOS API client.
func NewClient() (*Client, error) {
	c := &Client{}

	c.http = &http.Client{
		Transport: &http.Transport{
			DialContext: func(_ context.Context, _, _ string) (net.Conn, error) {
				return net.Dial("unix", "/run/hyperve-os/unix.socket")
			},
		},
	}

	return c, nil
}

func (c *Client) query(method string, path string) (*api.Response, error) {
	// Prepare the request.
	req, err := http.NewRequest(method, "http://hyperve-os/1.0"+path, nil)
	if err != nil {
		return nil, err
	}

	// Query the OS network state.
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, err
	}

	defer logger.WarnOnError(resp.Body.Close, "Failed to close response body")

	// Convert to an HyperVE response struct.
	apiResp := &api.Response{}

	err = json.NewDecoder(resp.Body).Decode(apiResp)
	if err != nil {
		return nil, err
	}

	// Quick validation.
	if apiResp.Type != "sync" || apiResp.StatusCode != http.StatusOK {
		return nil, errors.New("Bad response from HyperVEOS")
	}

	return apiResp, nil
}
