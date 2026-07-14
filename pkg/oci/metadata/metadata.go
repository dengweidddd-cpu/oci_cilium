// Copyright 2022 Authors of Cilium
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//See the License for the specific language governing permissions and
//limitations under the License.

package metadata

import (
	"encoding/json"
	"fmt"
	"net/http"
	"time"

	"github.com/cilium/cilium/pkg/safeio"
)

const (
	metadataBaseURL string = "http://169.254.169.254/opc/v2/"
)

func newClient() (*http.Client, error) {
	c := http.Client{Timeout: 10 * time.Second}
	return &c, nil
}

func getMetadata(client *http.Client, path string) (string, error) {
	url := metadataBaseURL + path
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return "", fmt.Errorf("create HTTP request failed: %v", err)
	}
	req.Header.Add("Authorization", "Bearer Oracle")

	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("HTTP request failed: %v", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("metadata service returned status code: %v", resp.StatusCode)
	}

	value, err := safeio.ReadAllLimit(resp.Body, safeio.MB)
	if err != nil {
		return "", fmt.Errorf("unable to read response for OCI metadata %q: %w", path, err)
	}

	return string(value), nil
}

// GetInstanceMetadata returns required OCI metadata
func GetInstanceMetadata() (instanceID, instanceShape, availabilityDomain, vcnID string, err error) {
	client, err := newClient()
	if err != nil {
		return
	}

	instanceID, err = getMetadata(client, "instance/id")
	if err != nil {
		return
	}

	instanceShape, err = getMetadata(client, "instance/shape")
	if err != nil {
		return
	}

	availabilityDomain, err = getMetadata(client, "instance/availabilityDomain")
	if err != nil {
		return
	}

	// VCN ID is not directly available from metadata service;
	// it will be resolved by the operator from the primary VNIC's subnet.

	return
}

// vnicMetadata represents a VNIC entry from the instance metadata service
type vnicMetadata struct {
	VnicID          string `json:"vnicId"`
	PrivateIP       string `json:"privateIp"`
	SubnetCidrBlock string `json:"subnetCidrBlock"`
	VirtualRouterIP string `json:"virtualRouterIp"`
	MacAddr         string `json:"macAddr"`
	NicIndex        int    `json:"nicIndex"`
	VlanTag         int    `json:"vlanTag"`
}

// GetPrimaryVNICID returns the VNIC ID of the primary (first) VNIC from the
// instance metadata service.
func GetPrimaryVNICID() (string, error) {
	client, err := newClient()
	if err != nil {
		return "", err
	}

	vnicsJSON, err := getMetadata(client, "vnics/")
	if err != nil {
		return "", fmt.Errorf("failed to get VNIC metadata: %w", err)
	}

	var vnics []vnicMetadata
	if err := json.Unmarshal([]byte(vnicsJSON), &vnics); err != nil {
		return "", fmt.Errorf("failed to parse VNIC metadata: %w", err)
	}

	if len(vnics) == 0 {
		return "", fmt.Errorf("no VNICs found in metadata")
	}

	return vnics[0].VnicID, nil
}
