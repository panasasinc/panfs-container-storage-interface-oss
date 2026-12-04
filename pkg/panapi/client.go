// Copyright 2026 VDURA Inc.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Package panapi is a client for the PanFS REST API (PanAPI).
// It covers the routes the CSI controller needs: volume create, list, get, patch and delete.
// Every call authenticates with a service account token taken from the StorageClass secret.
package panapi

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/panasasinc/panfs-container-storage-interface-oss/pkg/utils"
	"k8s.io/klog/v2"
)

const (
	// requestTimeout caps one PanAPI call; a shorter deadline on the caller's context wins.
	requestTimeout = 30 * time.Second

	// maxResponseBytes bounds how much of a response body the client reads.
	maxResponseBytes = 16 << 20

	volumesPath = "/api/v1/volumes"
	subnetsPath = "/api/v1/subnets"
	tenantsPath = "/api/v1/tenants"
	authMePath  = "/api/v1/auth/me"
)

var llog klog.Logger = klog.NewKlogr()

// plainHTTPWarned holds the hosts the plain HTTP warning was logged for, so it is logged once per host.
var plainHTTPWarned sync.Map

// Client talks to PanAPI on behalf of the CSI controller.
// The realm address and the credentials come from the secrets of each call, so one Client serves many realms.
type Client struct {
	mu sync.Mutex
	// httpClients caches one HTTP client per TLS configuration, so connections are reused.
	httpClients map[tlsSettings]*http.Client
}

// NewClient returns a Client ready for use.
func NewClient() *Client {
	return &Client{httpClients: make(map[tlsSettings]*http.Client)}
}

// endpoint is where and how to reach one realm.
type endpoint struct {
	baseURL string
	token   string
	tls     tlsSettings
}

// tlsSettings is how the certificate of a realm is verified.
type tlsSettings struct {
	// caCert is the PEM certificate to trust; empty means the system trust store.
	caCert string
	// skipVerify turns the verification of the realm certificate off.
	skipVerify bool
}

// APIURL returns the PanAPI base URL a StorageClass secret names in its api key.
// A bare host, with or without a port, means HTTPS; a full URL may use https:// or http://.
func APIURL(secrets map[string]string) (*url.URL, error) {
	key := utils.RealmConnectionContext.API

	value := secrets[key]
	if value == "" {
		return nil, fmt.Errorf("missing %s in secrets", key)
	}
	if !strings.Contains(value, "://") {
		value = "https://" + value
	}

	parsed, err := url.Parse(value)
	if err != nil || parsed.Hostname() == "" {
		return nil, fmt.Errorf("%s in secrets is not a host or a URL", key)
	}
	if parsed.Scheme != "https" && parsed.Scheme != "http" {
		return nil, fmt.Errorf("%s in secrets must use https:// or http://", key)
	}
	parsed.Path = strings.TrimRight(parsed.Path, "/")
	if parsed.Path != "" || parsed.RawQuery != "" || parsed.User != nil {
		return nil, fmt.Errorf("%s in secrets must be a host or a URL without a path", key)
	}
	return parsed, nil
}

// APIHost returns the host of the api key in the secret, in the form a panfs:// URL takes.
// The node mounts volumes from it when the volume context names no mount address.
func APIHost(secrets map[string]string) (string, error) {
	parsed, err := APIURL(secrets)
	if err != nil {
		return "", err
	}
	return mountHost(parsed.Hostname()), nil
}

// MountSource reads the rmlist that the controller put in the volume context.
// The rmlist is one address, or several separated by ";" as PanAPI returns them; a comma is accepted too.
// It returns the host of the panfs:// URL, which is the first address, and the mount option that names
// the whole list: rmlist=(a;b). The addresses are joined with ";" because mount -o separates its options
// with commas.
func MountSource(rmlist string) (host, option string, err error) {
	addresses := SplitRMList(rmlist)
	if len(addresses) == 0 {
		return "", "", fmt.Errorf(`rmlist %q must be a list of host names or IP addresses, separated by ";"`, rmlist)
	}
	for _, address := range addresses {
		if strings.ContainsAny(address, "/ \t\n()\"'") {
			return "", "", fmt.Errorf(`rmlist %q must be a list of host names or IP addresses, separated by ";"`, rmlist)
		}
	}
	return mountHost(strings.Trim(addresses[0], "[]")), "rmlist=(" + strings.Join(addresses, ";") + ")", nil
}

// mountHost puts an IPv6 address in brackets, as a panfs:// URL needs it.
func mountHost(host string) string {
	if strings.Contains(host, ":") {
		return "[" + host + "]"
	}
	return host
}

// endpointFromSecrets reads the PanAPI address and the credentials from a StorageClass secret.
func endpointFromSecrets(secrets map[string]string) (endpoint, error) {
	keys := utils.RealmConnectionContext

	token := secrets[keys.Token]
	if token == "" {
		return endpoint{}, fmt.Errorf("%w: missing %s in secrets", ErrorInvalidArgument, keys.Token)
	}

	parsed, err := APIURL(secrets)
	if err != nil {
		return endpoint{}, fmt.Errorf("%w: %v", ErrorInvalidArgument, err)
	}
	if parsed.Scheme == "http" {
		if _, warned := plainHTTPWarned.LoadOrStore(parsed.Host, true); !warned {
			llog.Info("WARNING: PanAPI is reached over plain HTTP; the API token crosses the network in clear text",
				"host", parsed.Host)
		}
	}

	settings := tlsSettings{caCert: secrets[keys.CACert]}
	if value := secrets[keys.InsecureSkipTLSVerify]; value != "" {
		settings.skipVerify, err = strconv.ParseBool(value)
		if err != nil {
			return endpoint{}, fmt.Errorf("%w: %s in secrets must be true or false",
				ErrorInvalidArgument, keys.InsecureSkipTLSVerify)
		}
	}

	return endpoint{baseURL: parsed.String(), token: token, tls: settings}, nil
}

// httpClient returns the cached HTTP client for the TLS settings, creating it on first use.
// Without a CA certificate the system trust store is used. With skipVerify the realm certificate
// is not verified at all, and the CA certificate is not read.
func (c *Client) httpClient(settings tlsSettings) (*http.Client, error) {
	c.mu.Lock()
	defer c.mu.Unlock()

	if hc, ok := c.httpClients[settings]; ok {
		return hc, nil
	}

	transport := http.DefaultTransport.(*http.Transport).Clone()
	switch {
	case settings.skipVerify:
		llog.Info("WARNING: the PanAPI certificate is not verified; the API token can be read by a host that poses as the realm",
			"key", utils.RealmConnectionContext.InsecureSkipTLSVerify)
		// The administrator asked for it in the secret, for a realm whose certificate cannot be verified.
		transport.TLSClientConfig = &tls.Config{InsecureSkipVerify: true, MinVersion: tls.VersionTLS12} //nolint:gosec
	case settings.caCert != "":
		pool := x509.NewCertPool()
		if !pool.AppendCertsFromPEM([]byte(settings.caCert)) {
			return nil, fmt.Errorf("%w: %s holds no PEM certificate",
				ErrorInvalidArgument, utils.RealmConnectionContext.CACert)
		}
		transport.TLSClientConfig = &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}
	}

	hc := &http.Client{Transport: transport}
	c.httpClients[settings] = hc
	return hc, nil
}

// certificateHint returns advice for an error that is a failed check of the realm certificate, and "" for
// every other error. The reader of the error is the person who can change the Secret, so name its keys.
func certificateHint(err error) string {
	var verification *tls.CertificateVerificationError
	if !errors.As(err, &verification) {
		return ""
	}
	keys := utils.RealmConnectionContext
	return fmt.Sprintf(". Hint: the certificate of the realm cannot be verified. If a private CA signed it and it "+
		"names the address of the realm, add the certificate of that CA to the realm credentials Secret as the key %q. "+
		"Otherwise add the key %q with the value \"true\" to that Secret: the connection stays encrypted, "+
		"but the identity of the realm is not checked",
		keys.CACert, keys.InsecureSkipTLSVerify)
}

// do sends one authenticated request and decodes a JSON response into out when out is not nil.
// The CSI driver passes the error text to Kubernetes, so the token is removed from it: a server or a
// proxy may echo the request headers in its response body.
func (c *Client) do(ctx context.Context, secrets map[string]string, method, path string, in, out any) error {
	ep, err := endpointFromSecrets(secrets)
	if err != nil {
		return err
	}
	return redactToken(c.send(ctx, ep, method, path, in, out), ep.token)
}

// send does the work of do for a resolved endpoint.
func (c *Client) send(ctx context.Context, ep endpoint, method, path string, in, out any) error {
	hc, err := c.httpClient(ep.tls)
	if err != nil {
		return err
	}

	var body io.Reader
	if in != nil {
		payload, err := json.Marshal(in)
		if err != nil {
			return fmt.Errorf("%w: encode request: %v", ErrorInternal, err)
		}
		body = bytes.NewReader(payload)
	}

	ctx, cancel := context.WithTimeout(ctx, requestTimeout)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, method, ep.baseURL+path, body)
	if err != nil {
		return fmt.Errorf("%w: build request: %v", ErrorInternal, err)
	}
	req.Header.Set("Authorization", "Bearer "+ep.token)
	req.Header.Set("Accept", "application/json")
	if in != nil {
		req.Header.Set("Content-Type", "application/json")
	}

	llog.V(5).Info("PanAPI request", "method", method, "path", path)
	resp, err := hc.Do(req)
	if err != nil {
		return fmt.Errorf("%w: %s %s: %v%s", ErrorUnavailable, method, path, err, certificateHint(err))
	}
	defer func() { _ = resp.Body.Close() }()

	data, err := io.ReadAll(io.LimitReader(resp.Body, maxResponseBytes))
	if err != nil {
		return fmt.Errorf("%w: read response of %s %s: %v", ErrorUnavailable, method, path, err)
	}

	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		return errorFromResponse(resp.StatusCode, data)
	}

	if out == nil {
		return nil
	}
	if err := json.Unmarshal(data, out); err != nil {
		return fmt.Errorf("%w: decode response of %s %s: %v", ErrorInternal, method, path, err)
	}
	return nil
}

// ParseVolumeID reports whether a CSI volume ID is a PanAPI volume id, and returns the id.
// The driver gives every volume it creates its PanAPI volume id as the CSI volume ID.
// A statically provisioned volume carries the volume name instead; a name that consists of digits only
// must be written with a leading slash, so that it is not taken for an id.
func ParseVolumeID(volumeID string) (int64, bool) {
	id, err := strconv.ParseUint(volumeID, 10, 32)
	if err != nil || id == 0 {
		return 0, false
	}
	return int64(id), true
}

// volumePath returns the route of the volume with the given PanAPI volume id.
func volumePath(id int64) string {
	return volumesPath + "/" + strconv.FormatInt(id, 10)
}

// CreateVolume creates a volume and returns it as PanAPI stores it.
// It returns ErrorAlreadyExist when PanAPI reports a conflict; the caller decides whether the volume really exists.
func (c *Client) CreateVolume(ctx context.Context, p CreateVolumeParams, secrets map[string]string) (*Volume, error) {
	req, err := buildCreateRequest(p)
	if err != nil {
		return nil, err
	}

	if req.StoragesetID, err = c.resolveStorageset(ctx, p.Parameters, secrets); err != nil {
		return nil, err
	}

	var created volumeCreateResponse
	if err := c.do(ctx, secrets, http.MethodPost, volumesPath, req, &created); err != nil {
		return nil, err
	}

	return c.GetVolume(ctx, strconv.FormatInt(created.ID, 10), secrets)
}

// GetVolume returns the volume with the given CSI volume ID, or ErrorNotFound.
// The CSI volume ID is a PanAPI volume id, or the volume name for a statically provisioned volume.
func (c *Client) GetVolume(ctx context.Context, volumeID string, secrets map[string]string) (*Volume, error) {
	id, ok := ParseVolumeID(volumeID)
	if !ok {
		return c.GetVolumeByName(ctx, volumeID, secrets)
	}

	var got volumeGetResponse
	if err := c.do(ctx, secrets, http.MethodGet, volumePath(id), nil, &got); err != nil {
		return nil, err
	}
	return &got.Volume, nil
}

// GetVolumeByName returns the volume with the given name, or ErrorNotFound.
// PanAPI has no lookup by name, so the client lists the volumes and matches the pathname.
func (c *Client) GetVolumeByName(ctx context.Context, name string, secrets map[string]string) (*Volume, error) {
	var list volumeListResponse
	if err := c.do(ctx, secrets, http.MethodGet, volumesPath, nil, &list); err != nil {
		return nil, err
	}

	pathname := "/" + strings.TrimPrefix(name, "/")
	for i := range list.Volumes {
		if list.Volumes[i].Pathname == pathname {
			return &list.Volumes[i], nil
		}
	}
	return nil, fmt.Errorf("%w: no volume with pathname %s", ErrorNotFound, pathname)
}

// resolveStorageset returns the id of the storageset a new volume goes to.
// A numeric parameter is the id and needs no request. A name, or no parameter at all, is resolved
// against the storagesets that are assigned to the tenant of the token.
func (c *Client) resolveStorageset(ctx context.Context, parameters, secrets map[string]string) (int64, error) {
	id, name, err := ParseStorageset(parameters)
	if err != nil {
		return 0, fmt.Errorf("%w: %v", ErrorInvalidArgument, err)
	}
	if id != 0 {
		return id, nil
	}

	var me authMeResponse
	if err := c.do(ctx, secrets, http.MethodGet, authMePath, nil, &me); err != nil {
		return 0, err
	}
	var assigned tenantStoragesetsResponse
	path := tenantsPath + "/" + url.PathEscape(me.TenantID) + "/storagesets"
	if err := c.do(ctx, secrets, http.MethodGet, path, nil, &assigned); err != nil {
		return 0, err
	}
	if len(assigned.Storagesets) == 0 {
		return 0, fmt.Errorf("%w: no storageset is assigned to the tenant of the token", ErrorInvalidArgument)
	}
	if name == "" {
		return assigned.Storagesets[0].ID, nil
	}

	names := make([]string, 0, len(assigned.Storagesets))
	for _, storageset := range assigned.Storagesets {
		if storageset.Name == name {
			return storageset.ID, nil
		}
		names = append(names, strconv.Quote(storageset.Name))
	}
	return 0, fmt.Errorf("%w: parameter %s: no storageset named %q is assigned to the tenant (assigned: %s)",
		ErrorInvalidArgument, StoragesetParameter, name, strings.Join(names, ", "))
}

// GetMountAddress returns the address the nodes mount the volumes of the token's tenant from:
// the rmlist of the mount recipe of the tenant subnet, as PanAPI returns it: one address, or several
// separated by ";". It returns "" when the tenant has no subnet;
// the volumes are then reachable at the PanAPI host.
func (c *Client) GetMountAddress(ctx context.Context, secrets map[string]string) (string, error) {
	var list subnetListResponse
	if err := c.do(ctx, secrets, http.MethodGet, subnetsPath, nil, &list); err != nil {
		return "", err
	}
	if len(list.Subnets) == 0 {
		return "", nil
	}

	// A tenant has one subnet today. With more than one, PanAPI does not say which subnet serves a volume,
	// so the first one is used.
	var info mountInfoResponse
	path := subnetsPath + "/" + url.PathEscape(list.Subnets[0].ID) + "/mount-info"
	if err := c.do(ctx, secrets, http.MethodGet, path, nil, &info); err != nil {
		return "", err
	}
	return strings.TrimSpace(info.RMList), nil
}

// ExpandVolume raises the soft quota of a volume to sizeBytes.
// A hard quota smaller than the new size is raised with it; an unlimited hard quota stays unlimited.
func (c *Client) ExpandVolume(ctx context.Context, volumeID string, sizeBytes int64, secrets map[string]string) error {
	vol, err := c.GetVolume(ctx, volumeID, secrets)
	if err != nil {
		return err
	}

	patch := volumePatchRequest{SoftQuotaBytes: &sizeBytes}
	if hard := vol.HardQuota(); hard > 0 && hard < sizeBytes {
		patch.HardQuotaBytes = &sizeBytes
	}

	return c.do(ctx, secrets, http.MethodPatch, volumePath(vol.ID), patch, nil)
}

// DeleteVolume deletes the volume with the given CSI volume ID.
// It returns ErrorNotFound when the volume does not exist.
func (c *Client) DeleteVolume(ctx context.Context, volumeID string, secrets map[string]string) error {
	id, ok := ParseVolumeID(volumeID)
	if !ok {
		vol, err := c.GetVolumeByName(ctx, volumeID, secrets)
		if err != nil {
			return err
		}
		id = vol.ID
	}
	return c.do(ctx, secrets, http.MethodDelete, volumePath(id), nil, nil)
}
