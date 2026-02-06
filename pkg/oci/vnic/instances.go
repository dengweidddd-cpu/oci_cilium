// Copyright 2022 Authors of Cilium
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

package vnic

import (
	"context"
	"time"

	operatorOption "github.com/cilium/cilium/operator/option"
	"github.com/cilium/cilium/pkg/ipam"
	ipamTypes "github.com/cilium/cilium/pkg/ipam/types"
	v2 "github.com/cilium/cilium/pkg/k8s/apis/cilium.io/v2"
	"github.com/cilium/cilium/pkg/lock"
	"github.com/cilium/cilium/pkg/oci/types"
	vnicTypes "github.com/cilium/cilium/pkg/oci/vnic/types"

	"github.com/sirupsen/logrus"
)

// OCIAPI is the API surface used of the ECS API
type OCIAPI interface {
	ListInstances(ctx context.Context, vcns ipamTypes.VirtualNetworkMap, subnets ipamTypes.SubnetMap) (*ipamTypes.InstanceMap, error)
	ListSubnets(ctx context.Context) (ipamTypes.SubnetMap, error)
	GetVPC(ctx context.Context, vpcID string) (*ipamTypes.VirtualNetwork, error)
	ListVCNs(ctx context.Context) (ipamTypes.VirtualNetworkMap, error)
	GetSecurityGroups(ctx context.Context) (types.SecurityGroupMap, error)
	AttachNetworkInterface(ctx context.Context, instanceID, eniID string) (string, error)
	WaitVNICAttached(ctx context.Context, vnicAttachmentID string) (*vnicTypes.VNIC, error)
	AssignPrivateIPAddresses(ctx context.Context, eniID string, toAllocate int) ([]string, error)
	UnassignPrivateIPAddresses(ctx context.Context, eniID string, addresses []string) error
	GetInstance(ctx context.Context, instanceID string) (*types.Instance, error)
	GetVnicAttachments(ctx context.Context, compartmentID string, instanceID *string) ([]types.VnicAttachment, error)
	GetVnic(ctx context.Context, vnicID string) (*types.Vnic, error)
	ListPrivateIPs(ctx context.Context, vnicID string) ([]types.PrivateIP, error)
	// 新增：获取实例级的 max VNIC attachments，用于覆盖形状目录的静态上限
	GetInstanceMaxVnicAttachments(ctx context.Context, instanceID string) (int, error)
}

// func (o OCIAPI) GetInstance(ctx context.Context, d string) (any, any) {
// 	panic("unimplemented")
// } del by dw

// InstancesManager maintains the list of instances. It must be kept up to date
// by calling resync() regularly.
type InstancesManager struct {
	mutex          lock.RWMutex
	instances      *ipamTypes.InstanceMap
	subnets        ipamTypes.SubnetMap
	vcns           ipamTypes.VirtualNetworkMap
	securityGroups types.SecurityGroupMap
	api            OCIAPI
}

// NewInstancesManager returns a new instances manager
func NewInstancesManager(api OCIAPI) *InstancesManager {
	return &InstancesManager{
		instances: ipamTypes.NewInstanceMap(),
		api:       api,
	}
}

// CreateNode
func (m *InstancesManager) CreateNode(obj *v2.CiliumNode, node *ipam.Node) ipam.NodeOperations {
	return &Node{k8sObj: obj, manager: m, node: node, instanceID: node.InstanceID()}
}

// GetPoolQuota returns the number of available IPs in all IP pools
func (m *InstancesManager) GetPoolQuota() ipamTypes.PoolQuotaMap {
	pool := ipamTypes.PoolQuotaMap{}
	for subnetID, subnet := range m.ListSubnets() {
		pool[ipamTypes.PoolID(subnetID)] = ipamTypes.PoolQuota{
			AvailabilityZone: subnet.AvailabilityZone,
			AvailableIPs:     subnet.AvailableAddresses,
		}
	}
	return pool
}

// Resync fetches the list of ECS instances and subnets and updates the local
// cache in the instanceManager. It returns the time when the resync has
// started or time.Time{} if it did not complete.
func (m *InstancesManager) Resync(ctx context.Context) time.Time {
	resyncStart := time.Now()

	vcns, err := m.api.ListVCNs(ctx)
	if err != nil {
		log.WithError(err).Warning("Unable to synchronize VPC list")
		return time.Time{}
	}

	subnets, err := m.api.ListSubnets(ctx)
	if err != nil {
		log.WithError(err).Warning("Unable to retrieve subnets list")
		return time.Time{}
	}

	// Apply subnet-ids-filter from operator configuration
	// This ensures only whitelisted subnets are cached and used for VNIC creation
	subnetIDsFilter := operatorOption.Config.IPAMSubnetsIDs
	if len(subnetIDsFilter) > 0 {
		log.WithField("subnetIDsFilter", subnetIDsFilter).Info("Applying subnet-ids-filter to cached subnets")

		// Build whitelist map for fast lookup
		whitelistMap := make(map[string]bool)
		for _, id := range subnetIDsFilter {
			whitelistMap[id] = true
		}

		// Filter subnets - only keep those in whitelist
		filteredSubnets := make(ipamTypes.SubnetMap)
		for id, subnet := range subnets {
			if whitelistMap[id] {
				filteredSubnets[id] = subnet
				log.WithFields(logrus.Fields{
					"subnetID":   id,
					"subnetCIDR": subnet.CIDR.String(),
				}).Info("Subnet included in whitelist")
			} else {
				log.WithFields(logrus.Fields{
					"subnetID":   id,
					"subnetCIDR": subnet.CIDR.String(),
				}).Debug("Subnet excluded by subnet-ids-filter")
			}
		}
		subnets = filteredSubnets

		log.WithFields(logrus.Fields{
			"totalSubnets": len(filteredSubnets),
			"filterCount":  len(subnetIDsFilter),
		}).Info("Subnet filtering applied successfully")
	}

	// securityGroups, err := m.api.GetSecurityGroups(ctx)
	// if err != nil {
	// 	log.WithError(err).Warning("Unable to retrieve ECS security group list")
	// 	return time.Time{}
	// }

	instances, err := m.api.ListInstances(ctx, vcns, subnets)
	if err != nil {
		log.WithError(err).Warning("Unable to synchronize OCI interface list")
		return time.Time{}
	}

	log.WithFields(logrus.Fields{
		"numInstances": instances.NumInstances(),
		"numVCNs":      len(vcns),
		"numSubnets":   len(subnets),
		// "numSecurityGroups": len(securityGroups),
	}).Info("Synchronize vcn/subnet/instance/vnic information from OCI successful")

	m.mutex.Lock()
	m.vcns = vcns
	m.subnets = subnets
	m.instances = instances
	// m.securityGroups = securityGroups
	m.mutex.Unlock()

	return resyncStart
}

// ListSubnets returns all the tracked subnets
// The returned subnetMap is immutable so it can be safely accessed
func (m *InstancesManager) ListSubnets() ipamTypes.SubnetMap {
	m.mutex.RLock()
	defer m.mutex.RUnlock()

	subnetsCopy := make(ipamTypes.SubnetMap)
	for k, v := range m.subnets {
		subnetsCopy[k] = v
	}

	return subnetsCopy
}

// GetSubnet returns subnet by id
func (m *InstancesManager) GetSubnet(id string) *ipamTypes.Subnet {
	m.mutex.RLock()
	defer m.mutex.RUnlock()
	return m.subnets[id]
}

// ForeachInstance will iterate over each instance inside `instances`, and call
// `fn`. This function is read-locked for the entire execution.
func (m *InstancesManager) ForeachInstance(instanceID string, fn ipamTypes.InterfaceIterator) {
	m.mutex.RLock()
	defer m.mutex.RUnlock()
	m.instances.ForeachInterface(instanceID, fn)
}

// UpdateVNIC updates the VNIC definition of an VNIC for a particular instance. If
// the VNIC is already known, the definition is updated, otherwise the VNIC is
// added to the instance.
func (m *InstancesManager) UpdateVNIC(instanceID string, eni *vnicTypes.VNIC) {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	eniRevision := ipamTypes.InterfaceRevision{Resource: eni}
	m.instances.Update(instanceID, eniRevision)
}

// FindSubnet returns the subnet with the fewest available addresses, matching vpc, ad, subnet IDs and tags
func (m *InstancesManager) FindSubnet(vpc, ad string, toAllocate int, subnetIDs []string, subnetTags ipamTypes.Tags) *ipamTypes.Subnet {
	var bestSubnet *ipamTypes.Subnet

	// Build subnet ID whitelist map for fast lookup
	subnetIDMap := make(map[string]bool)
	for _, id := range subnetIDs {
		subnetIDMap[id] = true
	}

	for _, subnet := range m.ListSubnets() {
		scopedLog := log.WithFields(logrus.Fields{
			"vpcFilter":                  vpc,
			"vpcOfSubnet":                subnet.VirtualNetworkID,
			"availabilityDomainFilter":   ad,
			"availabilityDomainOfSubnet": subnet.AvailabilityZone,
			"numIPstoAllocate":           toAllocate,
			"numIPsAvailableOfSubnet":    subnet.AvailableAddresses,
			"subnetIDsFilter":            subnetIDs,
			"subnetID":                   subnet.ID,
			"tagsFilter":                 subnetTags,
			"tagsOfSubnet":               subnet.Tags,
		})

		if subnet.VirtualNetworkID != vpc {
			scopedLog.Info("FindSubnet: skip this subnet due to VCN mismatch")
			continue
		}

		// If SubnetIDs are specified, check if this subnet is in the whitelist
		if len(subnetIDs) > 0 {
			if !subnetIDMap[subnet.ID] {
				scopedLog.Info("FindSubnet: skip this subnet - not in subnet-ids whitelist")
				continue
			}
			scopedLog.Info("FindSubnet: subnet matched by subnet-ids whitelist")
		}

		// if subnet.AvailabilityZone == "" {
		// 	scopedLog.Debug("FindSubnet: skip availability domain filter as this is an OCI regional subnet")
		// } else {
		// 	if subnet.AvailabilityZone != ad {
		// 		scopedLog.Info("FindSubnet: skip this subnet due to availability domain mismatch")
		// 		continue
		// 	}
		// }

		if subnet.AvailableAddresses < toAllocate {
			scopedLog.Info("FindSubnet: skip this subnet due toAllocate too big")
			continue
		}

		// If SubnetIDs are not specified, check tags (backward compatible)
		if len(subnetIDs) == 0 {
			if !subnet.Tags.Match(subnetTags) {
				scopedLog.Info("FindSubnet: skip this subnet due to subnet labels mismatch")
				continue
			}
		}

		if bestSubnet == nil || bestSubnet.AvailableAddresses > subnet.AvailableAddresses {
			bestSubnet = subnet
			scopedLog.Info("FindSubnet: subnet selected as the latest best candidate")
		}
	}

	return bestSubnet
}

// FindSecurityGroupByTags returns the security groups matching VPC ID and all required tags
// The returned security groups slice is immutable so it can be safely accessed
func (m *InstancesManager) FindSecurityGroupByTags(vpcID string, required ipamTypes.Tags) []*types.SecurityGroup {
	m.mutex.RLock()
	defer m.mutex.RUnlock()

	securityGroups := []*types.SecurityGroup{}
	for _, securityGroup := range m.securityGroups {
		if securityGroup.VPCID == vpcID && securityGroup.Tags.Match(required) {
			securityGroups = append(securityGroups, securityGroup)
		}
	}

	return securityGroups
}

// DeleteInstance delete instance from m.instances
func (m *InstancesManager) DeleteInstance(instanceID string) {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	m.instances.Delete(instanceID)
}

// HasInstance returns whether the instance is in instances
func (m *InstancesManager) HasInstance(instanceID string) bool {
	m.mutex.RLock()
	defer m.mutex.RUnlock()
	return m.instances.Exists(instanceID)
}

// InstanceSync syncs the instance data for a specific instance
func (m *InstancesManager) InstanceSync(ctx context.Context, instanceID string) time.Time {
	resyncStart := time.Now()

	// We still need VCNs and subnets information
	vcns, err := m.api.ListVCNs(ctx)
	if err != nil {
		log.WithError(err).Warning("Unable to synchronize VPC list")
		return time.Time{}
	}

	subnets, err := m.api.ListSubnets(ctx)
	if err != nil {
		log.WithError(err).Warning("Unable to retrieve subnets list")
		return time.Time{}
	}

	// Apply subnet-ids-filter from operator configuration (same as Resync)
	subnetIDsFilter := operatorOption.Config.IPAMSubnetsIDs
	if len(subnetIDsFilter) > 0 {
		// Build whitelist map for fast lookup
		whitelistMap := make(map[string]bool)
		for _, id := range subnetIDsFilter {
			whitelistMap[id] = true
		}

		// Filter subnets - only keep those in whitelist
		filteredSubnets := make(ipamTypes.SubnetMap)
		for id, subnet := range subnets {
			if whitelistMap[id] {
				filteredSubnets[id] = subnet
			}
		}
		subnets = filteredSubnets
	}

	// Create a new instance map for this specific instance
	instances := ipamTypes.NewInstanceMap()

	instance, err := m.api.GetInstance(ctx, instanceID)
	if err != nil {
		log.WithError(err).Warning("Unable to get instance details")
		return time.Time{}
	}

	vnicAttachments, err := m.api.GetVnicAttachments(ctx, instance.CompartmentId, &instance.Id)
	if err != nil {
		log.WithError(err).Warning("Unable to get VNIC attachments")
		return time.Time{}
	}

	for _, va := range vnicAttachments {
		if va.VnicId == "" {
			continue
		}

		v, err := m.api.GetVnic(ctx, va.VnicId)
		if err != nil {
			log.WithError(err).Warning("Unable to get VNIC details")
			continue
		}

		// Get VCN ID from subnet
		vcnID := ""
		subnetID := *v.SubnetId
		if subnet, ok := subnets[subnetID]; ok {
			vcnID = subnet.VirtualNetworkID
		}

		vnic := &vnicTypes.VNIC{
			ID:        va.VnicId,
			IsPrimary: *v.IsPrimary,
			Subnet: vnicTypes.OciSubnet{
				ID: subnetID,
			},
			VCN: vnicTypes.OciVCN{
				ID: vcnID,
			},
			Addresses: []string{},
		}

		if v.PrivateIp != nil {
			vnic.Addresses = append(vnic.Addresses, *v.PrivateIp)
		}

		privateIPs, err := m.api.ListPrivateIPs(ctx, va.VnicId)
		if err != nil {
			log.WithError(err).Warning("Unable to list private IPs")
			continue
		}

		for _, ip := range privateIPs {
			if ip.IpAddress != nil {
				vnic.Addresses = append(vnic.Addresses, *ip.IpAddress)
			}
		}

		instances.Update(instanceID, ipamTypes.InterfaceRevision{
			Resource: vnic,
		})
	}

	m.mutex.Lock()
	// Update only this instance in the map
	// Delete the old instance data first
	m.instances.Delete(instanceID)
	// Now update with the newly synced instance data
	instances.ForeachInterface(instanceID, func(instanceID, interfaceID string, rev ipamTypes.InterfaceRevision) error {
		m.instances.Update(instanceID, rev)
		return nil
	})
	m.vcns = vcns
	m.subnets = subnets
	m.mutex.Unlock()

	log.WithFields(logrus.Fields{
		"instanceID": instanceID,
	}).Info("InstanceSync completed successfully")

	return resyncStart
}
