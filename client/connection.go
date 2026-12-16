package hyperve

import (
	"context"
	"crypto/sha256"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/gorilla/websocket"
	"github.com/zitadel/oidc/v3/pkg/oidc"

	"github.com/bimacoding/hyperve/v7/shared/api"
	"github.com/bimacoding/hyperve/v7/shared/logger"
	"github.com/bimacoding/hyperve/v7/shared/simplestreams"
	"github.com/bimacoding/hyperve/v7/shared/util"
)

// ConnectionArgs represents a set of common connection properties.
type ConnectionArgs struct {
	// TLS certificate of the remote server. If not specified, the system CA is used.
	TLSServerCert string

	// TLS certificate to use for client authentication.
	TLSClientCert string

	// TLS key to use for client authentication.
	TLSClientKey string

	// TLS CA to validate against when in PKI mode.
	TLSCA string

	// User agent string
	UserAgent string

	// Maximum size of an API response read from the server, 0 for no limit
	MaxResponseSize int64

	// Authentication type
	AuthType string

	// Custom proxy
	Proxy func(*http.Request) (*url.URL, error)

	// Custom HTTP Client (used as base for the connection)
	HTTPClient *http.Client

	// TransportWrapper wraps the *http.Transport set by HyperVE
	TransportWrapper func(*http.Transport) HTTPTransporter

	// Controls whether a client verifies the server's certificate chain and host name.
	InsecureSkipVerify bool

	// Controls whether to perform an exact certificate match (will ignore expiry).
	IdenticalCertificate bool

	// Cookie jar
	CookieJar http.CookieJar

	// OpenID Connect tokens
	OIDCTokens *oidc.Tokens[*oidc.IDTokenClaims]

	// Do not block for OIDC authentication
	OIDCNonInteractive bool

	// Skip the event listener endpoint
	SkipGetEvents bool

	// Skip automatic GetServer request upon connection
	SkipGetServer bool

	// Caching support for image servers
	CachePath   string
	CacheExpiry time.Duration

	// Temp storage.
	TempPath string
}

// ConnectHyperVE lets you connect to a remote HyperVE daemon over HTTPs.
//
// A client certificate (TLSClientCert) and key (TLSClientKey) must be provided.
//
// If connecting to an HyperVE daemon running in PKI mode, the PKI CA (TLSCA) must also be provided.
//
// Unless the remote server is trusted by the system CA, the remote certificate must be provided (TLSServerCert).
func ConnectHyperVE(uri string, args *ConnectionArgs) (InstanceServer, error) {
	return ConnectHyperVEWithContext(context.Background(), uri, args)
}

// ConnectHyperVEWithContext lets you connect to a remote HyperVE daemon over HTTPs with context.Context.
//
// A client certificate (TLSClientCert) and key (TLSClientKey) must be provided.
//
// If connecting to an HyperVE daemon running in PKI mode, the PKI CA (TLSCA) must also be provided.
//
// Unless the remote server is trusted by the system CA, the remote certificate must be provided (TLSServerCert).
func ConnectHyperVEWithContext(ctx context.Context, uri string, args *ConnectionArgs) (InstanceServer, error) {
	// Cleanup URL
	uri = strings.TrimSuffix(uri, "/")

	logger.Debug("Connecting to a remote HyperVE over HTTPS", logger.Ctx{"url": uri})

	return httpsHyperVE(ctx, uri, args)
}

// ConnectHyperVEHTTP lets you connect to a VM agent over a VM socket.
func ConnectHyperVEHTTP(args *ConnectionArgs, client *http.Client) (InstanceServer, error) {
	return ConnectHyperVEHTTPWithContext(context.Background(), args, client)
}

// ConnectHyperVEHTTPWithContext lets you connect to a VM agent over a VM socket with context.Context.
func ConnectHyperVEHTTPWithContext(ctx context.Context, args *ConnectionArgs, client *http.Client) (InstanceServer, error) {
	// Use empty args if not specified
	if args == nil {
		args = &ConnectionArgs{}
	}

	httpBaseURL, err := url.Parse("https://custom.socket")
	if err != nil {
		return nil, err
	}

	ctxConnected, ctxConnectedCancel := context.WithCancel(context.Background())

	// Initialize the client struct
	server := ProtocolHyperVE{
		ctx:                ctx,
		httpBaseURL:        *httpBaseURL,
		httpProtocol:       "custom",
		httpUserAgent:      args.UserAgent,
		ctxConnected:       ctxConnected,
		ctxConnectedCancel: ctxConnectedCancel,
		eventConns:         make(map[string]*websocket.Conn),
		eventListeners:     make(map[string][]*EventListener),
		skipEvents:         args.SkipGetEvents,
		maxResponseSize:    args.MaxResponseSize,
		tempPath:           args.TempPath,
	}

	// Setup the HTTP client
	server.http = client

	// Test the connection and seed the server information
	if !args.SkipGetServer {
		serverStatus, _, err := server.GetServer()
		if err != nil {
			return nil, err
		}

		// Record the server certificate
		server.httpCertificate = serverStatus.Environment.Certificate
	}

	return &server, nil
}

// ConnectHyperVEUnix lets you connect to a remote HyperVE daemon over a local unix socket.
//
// If the path argument is empty, then $HYPERVE_SOCKET will be used, if
// unset $HYPERVE_DIR/unix.socket will be used and if that one isn't set
// either, then the path will default to an active or default socket.
func ConnectHyperVEUnix(path string, args *ConnectionArgs) (InstanceServer, error) {
	return ConnectHyperVEUnixWithContext(context.Background(), path, args)
}

var defaultSocketDirs = []string{"/run/hyperve", "/var/lib/hyperve"}

func socketForDir(dir string) (string, string) {
	path := filepath.Join(dir, "unix.socket")
	userPath := filepath.Join(dir, "unix.socket.user")
	if !util.PathIsWritable(path) && util.PathIsWritable(userPath) {
		return userPath, fmt.Sprintf("user-%d", os.Geteuid())
	}

	return path, ""
}

func probeActiveUnixSocket(sock string) bool {
	conn, err := net.DialTimeout("unix", sock, 200*time.Millisecond)
	if err == nil {
		_ = conn.Close()
		return true
	}

	return false
}

// ResolveUnixSocket returns the Unix socket path and optional project name for a local Unix connection.
// If path is empty, it automatically resolves to an active or default socket.
func ResolveUnixSocket(path string) (string, string) {
	if path != "" {
		return path, ""
	}

	envSocket := os.Getenv("HYPERVE_SOCKET")
	if envSocket != "" {
		return envSocket, ""
	}

	envDir := os.Getenv("HYPERVE_DIR")
	if envDir != "" {
		return socketForDir(envDir)
	}

	// Collect the sockets present on disk.
	type candidate struct {
		path    string
		project string
	}

	candidates := []candidate{}
	for _, dir := range defaultSocketDirs {
		sock, proj := socketForDir(dir)

		_, err := os.Lstat(sock)
		if err == nil {
			candidates = append(candidates, candidate{path: sock, project: proj})
		}
	}

	if len(candidates) == 0 {
		return socketForDir(defaultSocketDirs[len(defaultSocketDirs)-1])
	}

	// Connecting wakes up socket-activated daemons, so only do it to tell a stale socket from an active one.
	if len(candidates) > 1 {
		for _, c := range candidates {
			if probeActiveUnixSocket(c.path) {
				return c.path, c.project
			}
		}
	}

	return candidates[0].path, candidates[0].project
}

// ConnectHyperVEUnixWithContext lets you connect to a remote HyperVE daemon over a local unix socket with context.Context.
//
// If the path argument is empty, then $HYPERVE_SOCKET will be used, if
// unset $HYPERVE_DIR/unix.socket will be used and if that one isn't set
// either, then the path will default to an active or default socket.
func ConnectHyperVEUnixWithContext(ctx context.Context, path string, args *ConnectionArgs) (InstanceServer, error) {
	logger.Debug("Connecting to a local HyperVE over a Unix socket")

	// Use empty args if not specified
	if args == nil {
		args = &ConnectionArgs{}
	}

	httpBaseURL, err := url.Parse("http://unix.socket")
	if err != nil {
		return nil, err
	}

	ctxConnected, ctxConnectedCancel := context.WithCancel(context.Background())

	// Determine the socket path
	path, projectName := ResolveUnixSocket(path)

	// Initialize the client struct
	server := ProtocolHyperVE{
		ctx:                ctx,
		httpBaseURL:        *httpBaseURL,
		httpUnixPath:       path,
		httpProtocol:       "unix",
		httpUserAgent:      args.UserAgent,
		ctxConnected:       ctxConnected,
		ctxConnectedCancel: ctxConnectedCancel,
		eventConns:         make(map[string]*websocket.Conn),
		eventListeners:     make(map[string][]*EventListener),
		skipEvents:         args.SkipGetEvents,
		maxResponseSize:    args.MaxResponseSize,
		project:            projectName,
		tempPath:           args.TempPath,
	}

	// Setup the HTTP client
	httpClient, err := unixHTTPClient(args, path)
	if err != nil {
		return nil, err
	}

	server.http = httpClient

	// Test the connection and seed the server information
	if !args.SkipGetServer {
		serverStatus, _, err := server.GetServer()
		if err != nil {
			return nil, err
		}

		// Record the server certificate
		server.httpCertificate = serverStatus.Environment.Certificate
	}

	return &server, nil
}

// ConnectPublicHyperVE lets you connect to a remote public HyperVE daemon over HTTPs.
//
// Unless the remote server is trusted by the system CA, the remote certificate must be provided (TLSServerCert).
func ConnectPublicHyperVE(uri string, args *ConnectionArgs) (ImageServer, error) {
	return ConnectPublicHyperVEWithContext(context.Background(), uri, args)
}

// ConnectPublicHyperVEWithContext lets you connect to a remote public HyperVE daemon over HTTPs with context.Context.
//
// Unless the remote server is trusted by the system CA, the remote certificate must be provided (TLSServerCert).
func ConnectPublicHyperVEWithContext(ctx context.Context, uri string, args *ConnectionArgs) (ImageServer, error) {
	logger.Debug("Connecting to a remote public HyperVE over HTTPS")

	// Cleanup URL
	uri = strings.TrimSuffix(uri, "/")

	return httpsHyperVE(ctx, uri, args)
}

// ConnectSimpleStreams lets you connect to a remote SimpleStreams image server over HTTPs.
//
// Unless the remote server is trusted by the system CA, the remote certificate must be provided (TLSServerCert).
func ConnectSimpleStreams(uri string, args *ConnectionArgs) (ImageServer, error) {
	logger.Debug("Connecting to a remote simplestreams server", logger.Ctx{"URL": uri})

	// Cleanup URL
	uri = strings.TrimSuffix(uri, "/")

	// Use empty args if not specified
	if args == nil {
		args = &ConnectionArgs{}
	}

	// Initialize the client struct
	server := ProtocolSimpleStreams{
		httpHost:        uri,
		httpUserAgent:   args.UserAgent,
		httpCertificate: args.TLSServerCert,
		tempPath:        args.TempPath,
	}

	// Setup the HTTP client
	httpClient, err := tlsHTTPClient(args.HTTPClient, args.TLSClientCert, args.TLSClientKey, args.TLSCA, args.TLSServerCert, args.InsecureSkipVerify, args.IdenticalCertificate, args.Proxy, args.TransportWrapper)
	if err != nil {
		return nil, err
	}

	server.http = httpClient

	// Get simplestreams client
	ssClient := simplestreams.NewClient(uri, *httpClient, args.UserAgent)
	ssClient.SetMaxSize(args.MaxResponseSize)
	server.ssClient = ssClient

	// Setup the cache
	if args.CachePath != "" {
		if !util.PathExists(args.CachePath) {
			return nil, fmt.Errorf("Cache directory %q doesn't exist", args.CachePath)
		}

		hashedURL := fmt.Sprintf("%x", sha256.Sum256([]byte(uri)))

		cachePath := filepath.Join(args.CachePath, hashedURL)
		cacheExpiry := args.CacheExpiry
		if cacheExpiry == 0 {
			cacheExpiry = time.Hour
		}

		if !util.PathExists(cachePath) {
			err := os.Mkdir(cachePath, 0o755)
			if err != nil {
				return nil, err
			}
		}

		ssClient.SetCache(cachePath, cacheExpiry)
	}

	return &server, nil
}

// ConnectOCI lets you connect to a remote OCI image registry over HTTPs.
//
// Unless the remote server is trusted by the system CA, the remote certificate must be provided (TLSServerCert).
func ConnectOCI(uri string, args *ConnectionArgs) (ImageServer, error) {
	logger.Debug("Connecting to a remote OCI server", logger.Ctx{"URL": uri})

	// Cleanup URL
	uri = strings.TrimSuffix(uri, "/")

	// Use empty args if not specified
	if args == nil {
		args = &ConnectionArgs{}
	}

	// Initialize the client struct
	server := ProtocolOCI{
		httpHost:        uri,
		httpUserAgent:   args.UserAgent,
		httpCertificate: args.TLSServerCert,

		cache:    map[string]ociInfo{},
		errors:   map[string]error{},
		tempPath: args.TempPath,
	}

	// Setup the HTTP client
	httpClient, err := tlsHTTPClient(args.HTTPClient, args.TLSClientCert, args.TLSClientKey, args.TLSCA, args.TLSServerCert, args.InsecureSkipVerify, args.IdenticalCertificate, args.Proxy, args.TransportWrapper)
	if err != nil {
		return nil, err
	}

	server.http = httpClient

	return &server, nil
}

// Internal function called by ConnectHyperVE and ConnectPublicHyperVE.
func httpsHyperVE(ctx context.Context, requestURL string, args *ConnectionArgs) (InstanceServer, error) {
	// Use empty args if not specified
	if args == nil {
		args = &ConnectionArgs{}
	}

	httpBaseURL, err := url.Parse(requestURL)
	if err != nil {
		return nil, err
	}

	ctxConnected, ctxConnectedCancel := context.WithCancel(context.Background())

	// Initialize the client struct
	server := ProtocolHyperVE{
		ctx:                ctx,
		httpCertificate:    args.TLSServerCert,
		httpBaseURL:        *httpBaseURL,
		httpProtocol:       "https",
		httpUserAgent:      args.UserAgent,
		ctxConnected:       ctxConnected,
		ctxConnectedCancel: ctxConnectedCancel,
		eventConns:         make(map[string]*websocket.Conn),
		eventListeners:     make(map[string][]*EventListener),
		skipEvents:         args.SkipGetEvents,
		maxResponseSize:    args.MaxResponseSize,
		tempPath:           args.TempPath,
	}

	if slices.Contains([]string{api.AuthenticationMethodOIDC}, args.AuthType) {
		server.RequireAuthenticated(true)
	}

	// Setup the HTTP client
	httpClient, err := tlsHTTPClient(args.HTTPClient, args.TLSClientCert, args.TLSClientKey, args.TLSCA, args.TLSServerCert, args.InsecureSkipVerify, args.IdenticalCertificate, args.Proxy, args.TransportWrapper)
	if err != nil {
		return nil, err
	}

	if args.CookieJar != nil {
		httpClient.Jar = args.CookieJar
	}

	server.http = httpClient
	if args.AuthType == api.AuthenticationMethodOIDC {
		server.setupOIDCClient(args.OIDCTokens, args.OIDCNonInteractive)
	}

	// Test the connection and seed the server information
	if !args.SkipGetServer {
		serverStatus, _, err := server.GetServer()
		if err != nil {
			return nil, err
		}

		// Record the server certificate when the connection was validated through a CA.
		if server.httpCertificate == "" {
			server.httpCertificate = serverStatus.Environment.Certificate
		}
	}

	return &server, nil
}
