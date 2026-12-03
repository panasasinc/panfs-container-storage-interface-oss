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

package driver

import (
	"encoding/json"
	"encoding/pem"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/container-storage-interface/spec/lib/go/csi"
	"github.com/panasasinc/panfs-container-storage-interface-oss/pkg/panapi"
	"github.com/panasasinc/panfs-container-storage-interface-oss/pkg/utils"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// leakToken is the API token of the requests in these tests. No gRPC status message may contain it.
const leakToken = "token-must-not-leak"

// failingRealm answers the volume lookup with an empty list, unless failLookup is set, and every other
// request with status and a PanAPI error body. With echoAuth the body repeats the Authorization header,
// as a misbehaving server or proxy might.
type failingRealm struct {
	status     int
	failLookup bool
	echoAuth   bool
}

func (f failingRealm) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if !f.failLookup && r.Method == http.MethodGet && r.URL.Path == "/api/v1/volumes" {
		_, _ = w.Write([]byte(`{"volumes":[]}`))
		return
	}

	detail := http.StatusText(f.status)
	if f.echoAuth {
		detail += "; request header Authorization: " + r.Header.Get("Authorization")
	}
	w.WriteHeader(f.status)
	_ = json.NewEncoder(w).Encode(map[string]string{"detail": detail})
}

// TestControllerErrorMessages checks that a failed PanAPI call reaches Kubernetes with its cause and the
// step that failed, under the gRPC code of the error. The errors come from the real PanAPI client.
func TestControllerErrorMessages(t *testing.T) {
	// A server that was started and closed leaves an address that refuses connections.
	closed := httptest.NewServer(http.NotFoundHandler())
	closedURL := closed.URL
	closed.Close()

	driver := &Driver{Name: DefaultDriverName, panfs: panapi.NewClient()}

	create := func(secrets map[string]string) error {
		_, err := driver.CreateVolume(t.Context(), &csi.CreateVolumeRequest{
			Name:               validVolumeName,
			CapacityRange:      &csi.CapacityRange{RequiredBytes: GB10Bytes},
			Parameters:         map[string]string{panapi.StoragesetParameter: "1"},
			Secrets:            secrets,
			VolumeCapabilities: mountCapabilities(),
		})
		return err
	}
	validate := func(secrets map[string]string) error {
		_, err := driver.ValidateVolumeCapabilities(t.Context(), &csi.ValidateVolumeCapabilitiesRequest{
			VolumeId:           validVolumeID,
			VolumeCapabilities: mountCapabilities(),
			Secrets:            secrets,
		})
		return err
	}
	expand := func(secrets map[string]string) error {
		_, err := driver.ControllerExpandVolume(t.Context(), &csi.ControllerExpandVolumeRequest{
			VolumeId:      validVolumeID,
			CapacityRange: &csi.CapacityRange{RequiredBytes: GB10Bytes},
			Secrets:       secrets,
		})
		return err
	}
	remove := func(secrets map[string]string) error {
		_, err := driver.DeleteVolume(t.Context(), &csi.DeleteVolumeRequest{VolumeId: validVolumeID, Secrets: secrets})
		return err
	}

	testCases := []struct {
		name     string
		realm    *failingRealm // nil means a realm address that refuses connections
		call     func(map[string]string) error
		wantCode codes.Code
		wantText []string
	}{
		{
			name:     "ConnectionRefused",
			call:     create,
			wantCode: codes.Unavailable,
			wantText: []string{`look up volume "validVolumeName": `, panapi.ErrorUnavailable.Error(), "connection refused"},
		},
		{
			name:     "Unauthorized",
			realm:    &failingRealm{status: http.StatusUnauthorized, failLookup: true},
			call:     create,
			wantCode: codes.Unauthenticated,
			wantText: []string{`look up volume "validVolumeName": `, "HTTP 401: Unauthorized"},
		},
		{
			name:     "Forbidden",
			realm:    &failingRealm{status: http.StatusForbidden},
			call:     create,
			wantCode: codes.Unauthenticated,
			wantText: []string{`create volume "validVolumeName": `, "HTTP 403: Forbidden"},
		},
		{
			name:     "NotFoundOnCreate",
			realm:    &failingRealm{status: http.StatusNotFound},
			call:     create,
			wantCode: codes.NotFound,
			wantText: []string{`create volume "validVolumeName": `, "HTTP 404: Not Found"},
		},
		{
			// A missing volume keeps its own message on validate and expand.
			name:     "NotFoundOnValidate",
			realm:    &failingRealm{status: http.StatusNotFound},
			call:     validate,
			wantCode: codes.NotFound,
			wantText: []string{VolumeNotFoundErrorStr},
		},
		{
			name:     "NotFoundOnExpand",
			realm:    &failingRealm{status: http.StatusNotFound},
			call:     expand,
			wantCode: codes.NotFound,
			wantText: []string{VolumeNotFoundErrorStr},
		},
		{
			name:     "ForbiddenOnValidate",
			realm:    &failingRealm{status: http.StatusForbidden},
			call:     validate,
			wantCode: codes.Unauthenticated,
			wantText: []string{"get volume 7: ", "HTTP 403: Forbidden"},
		},
		{
			name:     "ForbiddenOnExpand",
			realm:    &failingRealm{status: http.StatusForbidden},
			call:     expand,
			wantCode: codes.Unauthenticated,
			wantText: []string{"expand volume 7: ", "HTTP 403: Forbidden"},
		},
		{
			name:     "ForbiddenOnDelete",
			realm:    &failingRealm{status: http.StatusForbidden},
			call:     remove,
			wantCode: codes.Unauthenticated,
			wantText: []string{"delete volume 7: ", "HTTP 403: Forbidden"},
		},
		{
			name:     "TokenEchoedByRealm",
			realm:    &failingRealm{status: http.StatusUnauthorized, failLookup: true, echoAuth: true},
			call:     create,
			wantCode: codes.Unauthenticated,
			wantText: []string{`look up volume "validVolumeName": `, "Authorization: Bearer [REDACTED]"},
		},
	}

	for _, tc := range testCases {
		t.Run(tc.name, func(t *testing.T) {
			secrets := map[string]string{utils.RealmConnectionContext.Token: leakToken}
			caCert := ""
			if tc.realm == nil {
				secrets[utils.RealmConnectionContext.API] = closedURL
			} else {
				// Serve over TLS with a CA certificate in the secrets, so the test also proves that the
				// certificate does not reach the message.
				server := httptest.NewTLSServer(tc.realm)
				t.Cleanup(server.Close)
				caCert = string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw}))
				secrets[utils.RealmConnectionContext.API] = server.URL
				secrets[utils.RealmConnectionContext.CACert] = caCert
			}

			err := tc.call(secrets)

			got, ok := status.FromError(err)
			if !ok {
				t.Fatalf("error = %v, want a gRPC status", err)
			}
			if got.Code() != tc.wantCode {
				t.Errorf("code = %v, want %v (message %q)", got.Code(), tc.wantCode, got.Message())
			}
			for _, want := range tc.wantText {
				if !strings.Contains(got.Message(), want) {
					t.Errorf("message = %q, want it to contain %q", got.Message(), want)
				}
			}
			assertNoSecret(t, got.Message(), caCert)
		})
	}
}

// assertNoSecret fails the test when message contains the API token or the CA certificate.
func assertNoSecret(t *testing.T, message, caCert string) {
	t.Helper()
	if strings.Contains(message, leakToken) {
		t.Errorf("message %q contains the API token", message)
	}
	if strings.Contains(message, "BEGIN CERTIFICATE") || (caCert != "" && strings.Contains(message, caCert)) {
		t.Errorf("message %q contains the CA certificate", message)
	}
}
