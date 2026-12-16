//go:build linux && cgo && !agent

package state

import (
	"context"
	"net/http"
	"net/url"
	"time"

	"github.com/cowsql/go-cowsql/cluster"
	cowsqltls "github.com/cowsql/go-cowsql/cluster/tls"

	"github.com/bimacoding/hyperve/v7/internal/server/auth"
	"github.com/bimacoding/hyperve/v7/internal/server/bgp"
	clusterConfig "github.com/bimacoding/hyperve/v7/internal/server/cluster/config"
	"github.com/bimacoding/hyperve/v7/internal/server/db"
	"github.com/bimacoding/hyperve/v7/internal/server/dns"
	"github.com/bimacoding/hyperve/v7/internal/server/endpoints"
	"github.com/bimacoding/hyperve/v7/internal/server/events"
	"github.com/bimacoding/hyperve/v7/internal/server/firewall"
	"github.com/bimacoding/hyperve/v7/internal/server/fsmonitor"
	"github.com/bimacoding/hyperve/v7/internal/server/instance/instancetype"
	"github.com/bimacoding/hyperve/v7/internal/server/network/ovn"
	"github.com/bimacoding/hyperve/v7/internal/server/network/ovs"
	"github.com/bimacoding/hyperve/v7/internal/server/node"
	"github.com/bimacoding/hyperve/v7/internal/server/storage/linstor"
	"github.com/bimacoding/hyperve/v7/internal/server/sys"
	localtls "github.com/bimacoding/hyperve/v7/shared/tls"
)

type clusterGateway interface {
	LeaderAddress() (string, error)
	IsLeader(ctx context.Context) (bool, error)
	NewNotifier(ctx context.Context, networkCert cowsqltls.CertInfo, serverCert cowsqltls.CertInfo, policy cluster.NotifierPolicy) (cluster.Notifier, error)
}

// State is a gateway to the two main stateful components, the database
// and the operating system. It's typically used by model entities such as
// containers, volumes, etc. in order to perform changes.
type State struct {
	// Shutdown Context
	ShutdownCtx context.Context

	// Cancelled when the instances are being stopped along with the server.
	HostShutdownCtx context.Context

	// Databases
	DB *db.DB

	// BGP server
	BGP *bgp.Server

	// Cluster
	Cluster clusterGateway

	// DNS server
	DNS *dns.Server

	// OS access
	OS    *sys.OS
	Proxy func(req *http.Request) (*url.URL, error)

	// REST endpoints
	Endpoints *endpoints.Endpoints

	// Event server
	DevHyperVEEvents *events.DevHyperVEServer
	Events         *events.Server

	// Firewall instance
	Firewall firewall.Firewall

	// Server certificate
	ServerCert             func() *localtls.CertInfo
	UpdateCertificateCache func()

	// Available instance types based on operational drivers.
	InstanceTypes map[instancetype.Type]error

	// Filesystem monitor
	DevMonitor fsmonitor.FSMonitor

	// Global configuration
	GlobalConfig *clusterConfig.Config

	// Local configuration
	LocalConfig *node.Config

	// Local server name.
	ServerName string

	// Whether the server is clustered.
	ServerClustered bool

	// Local server start time.
	StartTime time.Time

	// Authorizer.
	Authorizer auth.Authorizer

	// OVN.
	OVN func() (*ovn.NB, *ovn.SB, error)

	// OVS.
	OVS func() (*ovs.VSwitch, error)

	// Linstor.
	Linstor func() (*linstor.Client, error)
}
