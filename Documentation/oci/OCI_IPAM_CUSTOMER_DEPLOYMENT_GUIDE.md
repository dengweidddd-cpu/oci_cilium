# Cilium OCI IPAM 客户部署指南

**面向用户**: 运维工程师、DevOps团队  
**前置要求**: 基本的Kubernetes和OCI知识  
**预计时间**: 2-3小时（首次部署）  
**Cilium**: Cilium v1.15.2 (OCI定制版)  
**K8s**：v1.28.15
**containerd**: v2.2.0
**OS**：Ubuntu 24.04.2 LTS
**Operator版本**: oci-1214-fix
**最后更新**: 2025年12月14日

---

## 📋 快速导航

- [全新节点部署实施清单](#全新节点部署实施清单)
- [功能验证](#功能验证)
- [常见问题](#常见问题)
- [故障排查](#故障排查)
- [生产环境最佳实践](#生产环境最佳实践)
- [快速参考卡片](#快速参考卡片)
- [附录](#附录)
- [高级主题与FAQ](#高级主题与faq)

---

## 全新节点部署实施清单

**适用场景**: 在全新的OCI服务器上从零开始部署Cilium  
**预计时间**: 3-4小时（包含环境准备）  
**前置条件**: 已有OCI账号和基本的Linux操作经验

### 阶段1: 环境准备 (30分钟)

#### 1.1 OCI资源清单

在开始之前，请确保你已准备好以下OCI资源的OCID：

```bash
# 创建环境变量文件
cat > ~/cilium-deployment-env.sh <<'EOF'
# OCI 基础资源
export VCN_OCID="ocid1.vcn.oc1.ap-singapore-2.xxx"
export COMPARTMENT_OCID="ocid1.compartment.oc1..xxx"

# Pod 网络 Subnet (推荐为每个AD创建一个)
export POD_SUBNET_1_OCID="ocid1.subnet.oc1.iad.aaaaaaaanunstijyowi32jjpfb4kihw6frohqazgj6pzhxxklaieyebqbcyq"  # AD-1
export POD_SUBNET_2_OCID="ocid1.subnet.oc1.ap-singapore-1.xxx"  # AD-2
export POD_SUBNET_3_OCID="ocid1.subnet.oc1.ap-singapore-1.xxx"  # AD-3

# VCN CIDR
export VCN_CIDR="10.0.0.0/16"

# Master节点IP (稍后获取)
export MASTER_NODE_IP=""
EOF

source ~/cilium-deployment-env.sh
```

#### 1.2 创建Kubernetes集群 (如果还没有)

##### **方式1: 使用OKE (Oracle Kubernetes Engine) - （未测试）**

在OCI控制台创建OKE集群，选择以下配置：
- Kubernetes版本: 1.25+
- 节点数量: 3个 (1 master + 2 workers)
- 节点规格: VM.Standard.E5.Flex (4 OCPU, 16GB RAM)
- CNI: 选择"No CNI"或稍后删除默认CNI

##### **方式2: 自建Kubernetes集群 (kubeadm部署)**

**前置条件**:
- 至少3台OCI VM实例 (1 master + 2 worker)
- 节点规格: VM.Standard.E5.Flex (4 OCPU, 16GB RAM)
- 操作系统: Ubuntu 22.04 或 Ubuntu 24.04 (推荐)
- 防火墙已配置允许Kubernetes所需端口

**步骤1: 环境准备 (所有节点)**

>   **重要**: Kubernetes 1.24+ 已移除对 Docker 作为容器运行时的内置支持。推荐直接使用 **containerd** 作为容器运行时，这也是目前的行业最佳实践。

```bash
# ============================================
# 1.1 基础系统配置
# ============================================

# 关闭防火墙 (如果使用Security List已放通端口)
sudo ufw disable

# 关闭swap (Kubernetes要求)
sudo swapoff -a
sudo sed -i '/ swap / s/^\(.*\)$/#\1/g' /etc/fstab

# 加载必要的内核模块
cat <<EOF | sudo tee /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF

sudo modprobe overlay
sudo modprobe br_netfilter

# 配置内核参数
cat <<EOF | sudo tee /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF

sudo sysctl --system

# 验证内核模块和参数
lsmod | grep br_netfilter
lsmod | grep overlay
sysctl net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables net.ipv4.ip_forward

# ============================================
# 1.2 安装 containerd (推荐的容器运行时)
# ============================================

# 安装依赖
sudo apt update
sudo apt install -y apt-transport-https ca-certificates curl gnupg

# 添加Docker官方GPG密钥 (containerd来自Docker仓库)
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg

# 添加Docker仓库
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
  sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

# 安装containerd
sudo apt update
sudo apt install -y containerd.io

# 生成默认配置并修改cgroup驱动为systemd
sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml > /dev/null

#   关键配置: 修改cgroup驱动为systemd (Kubernetes推荐)
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml

# 重启containerd
sudo systemctl restart containerd
sudo systemctl enable containerd

# 验证containerd状态
sudo systemctl status containerd --no-pager

# 配置crictl使用containerd (避免警告)
sudo tee /etc/crictl.yaml <<EOF
runtime-endpoint: unix:///var/run/containerd/containerd.sock
image-endpoint: unix:///var/run/containerd/containerd.sock
timeout: 10
debug: false
EOF

# ============================================
# 1.3 安装 kubeadm/kubelet/kubectl
# ============================================

# 方式1: 使用阿里云镜像 (国内推荐，但版本较旧，最高1.24.x)
# curl -fsSL https://mirrors.aliyun.com/kubernetes/apt/doc/apt-key.gpg | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
# echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://mirrors.aliyun.com/kubernetes/apt/ kubernetes-xenial main" | sudo tee /etc/apt/sources.list.d/kubernetes.list

# 方式2: 使用官方源 (推荐，版本更新)
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.28/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.28/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list

sudo apt update

# 安装指定版本 (推荐 1.28.x，与 containerd 2.x 兼容)
# 查看可用版本: apt-cache madison kubeadm
sudo apt install -y kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl

# 配置kubelet使用systemd cgroup驱动
cat <<EOF | sudo tee /etc/default/kubelet
KUBELET_EXTRA_ARGS=--cgroup-driver=systemd
EOF

sudo systemctl daemon-reload
sudo systemctl restart kubelet

# ============================================
# 1.4 (可选) 同时安装Docker用于镜像构建 sh
# ============================================
# 如果你需要在此节点上构建Cilium镜像，可以额外安装Docker
# 注意: Docker仅用于构建镜像，Kubernetes仍使用containerd运行容器

# sudo apt install -y docker-ce docker-ce-cli docker-buildx-plugin docker-compose-plugin
# sudo usermod -aG docker $USER
```

**步骤2: Master节点初始化**

```bash
# 在Master节点执行
# 注意: 替换 <MASTER_PRIVATE_IP> 为Master节点的私有IP

# 预拉取镜像 (使用阿里云镜像加速)
sudo kubeadm config images pull \
  --kubernetes-version v1.28.15 \
  --image-repository registry.aliyuncs.com/google_containers

# 初始化集群
#   重要: 替换 <MASTER_PRIVATE_IP> 为你的Master节点私有IP
sudo kubeadm init \
  --kubernetes-version v1.28.15 \
  --pod-network-cidr=10.244.0.0/16 \
  --apiserver-advertise-address=10.0.5.2 \
  --image-repository registry.aliyuncs.com/google_containers \
  --cri-socket unix:///var/run/containerd/containerd.sock

# 配置kubectl访问
mkdir -p $HOME/.kube
sudo cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
sudo chown $(id -u):$(id -g) $HOME/.kube/config


kubeadm join 10.0.5.2:6443 --token lsdrkl.3kw8hom1cglfx3lj \
        --discovery-token-ca-cert-hash sha256:d115e7c75b6c79f281f04ac4357c22cc7f6227328ad967c1262080881326163e 

# 保存join命令 (稍后Worker节点需要)
kubeadm token create --print-join-command > ~/k8s-join-command.txt
cat ~/k8s-join-command.txt
```

**  常见问题排查**:

如果 `kubeadm init` 失败，请按以下步骤排查：

```bash
# 1. 检查kubelet状态
sudo systemctl status kubelet

# 2. 查看kubelet日志
sudo journalctl -xeu kubelet --no-pager | tail -50

# 3. 检查containerd状态
sudo systemctl status containerd

# 4. 检查容器是否启动
sudo crictl ps -a

# 5. 如果需要重新初始化，先清理
sudo kubeadm reset -f
sudo rm -rf /etc/cni/net.d
sudo rm -rf $HOME/.kube/config
sudo iptables -F && sudo iptables -t nat -F && sudo iptables -t mangle -F && sudo iptables -X
```

**步骤3: Worker节点加入集群**

```bash
#   确保Worker节点已完成步骤1的所有配置 (containerd、内核参数等)

# 在每个Worker节点执行 (从Master节点获取join命令)
# 命令格式示例:
sudo kubeadm join 10.0.5.2:6443 --token 0o1tiz.cv21o9hztdar6r7f --discovery-token-ca-cert-hash sha256:d115e7c75b6c79f281f04ac4357c22cc7f6227328ad967c1262080881326163e

# 如果token过期，在Master节点重新生成:
# kubeadm token create --print-join-command
```

**步骤4: 验证集群状态**

```bash
# 在Master节点执行
kubectl get nodes
# 预期: 所有节点状态为NotReady (因为还没有CNI)
ubuntu@vnic1:~$ kubectl get nodes
NAME            STATUS     ROLES           AGE     VERSION
ash-cilium-w1   NotReady   <none>          41s     v1.28.15
ash-cilium-w2   NotReady   <none>          32s     v1.28.15
vnic1           NotReady   control-plane   8m12s   v1.28.15
ubuntu@vnic1:~$ 

kubectl get pods -A
# 预期: coredns Pod处于Pending状态
ubuntu@vnic1:~$ kubectl get pods -A
NAMESPACE     NAME                            READY   STATUS    RESTARTS   AGE
kube-system   coredns-66f779496c-8d9nn        0/1     Pending   0          8m41s
kube-system   coredns-66f779496c-gc8wg        0/1     Pending   0          8m41s
kube-system   etcd-vnic1                      1/1     Running   1          8m56s
kube-system   kube-apiserver-vnic1            1/1     Running   1          8m57s
kube-system   kube-controller-manager-vnic1   1/1     Running   1          8m56s
kube-system   kube-proxy-jntks                1/1     Running   0          88s
kube-system   kube-proxy-qnjst                1/1     Running   0          79s
kube-system   kube-proxy-rbclv                1/1     Running   0          8m41s
kube-system   kube-scheduler-vnic1            1/1     Running   1          8m56s
ubuntu@vnic1:~$ 
```

**步骤5: 删除kube-proxy (Cilium将接管)**

```bash
# Cilium KubeProxyReplacement模式会取代kube-proxy
kubectl delete daemonset kube-proxy -n kube-system

# 清理kube-proxy残留配置
kubectl -n kube-system delete configmap kube-proxy
```

**步骤6: 配置防火墙规则 (Ubuntu)**

```bash
# 所有节点执行
sudo apt update && sudo apt install -y iptables-persistent

# 设置默认策略
sudo iptables -P INPUT ACCEPT
sudo iptables -P OUTPUT ACCEPT
sudo iptables -P FORWARD ACCEPT

# 添加Kubernetes必要端口
sudo iptables -I INPUT -p tcp --dport 6443 -j ACCEPT   # K8s API Server
sudo iptables -I INPUT -p tcp --dport 10250 -j ACCEPT  # kubelet
sudo iptables -I INPUT -p tcp --dport 4240 -j ACCEPT   # Cilium health
sudo iptables -I INPUT -p tcp --dport 443 -j ACCEPT    # HTTPS
sudo iptables -I INPUT -p tcp --dport 10256 -j ACCEPT  # kube-proxy health (legacy)
sudo iptables -I INPUT -p tcp --dport 9879 -j ACCEPT   # Cilium metrics
sudo iptables -I INPUT -p tcp --dport 9890 -j ACCEPT   # Cilium Hubble

# 保存规则
sudo netfilter-persistent save

# 验证规则
sudo iptables -L INPUT -n --line-numbers | grep -E '6443|10250|4240'
ubuntu@vnic1:~$ sudo iptables -L INPUT -n --line-numbers | grep -E '6443|10250|4240'
5    ACCEPT     6    --  0.0.0.0/0            0.0.0.0/0            tcp dpt:4240
6    ACCEPT     6    --  0.0.0.0/0            0.0.0.0/0            tcp dpt:10250
7    ACCEPT     6    --  0.0.0.0/0            0.0.0.0/0            tcp dpt:6443
15   ACCEPT     6    --  0.0.0.0/0            0.0.0.0/0            tcp dpt:4240
17   ACCEPT     6    --  0.0.0.0/0            0.0.0.0/0            tcp dpt:6443
18   ACCEPT     6    --  0.0.0.0/0            0.0.0.0/0            tcp dpt:10250
ubuntu@vnic1:~$ 
```

**步骤7: 配置CoreDNS (解决DNS解析问题)**

```bash
# 方式1: 使用公共DNS (8.8.8.8)
kubectl patch configmap coredns -n kube-system --patch '
data:
  Corefile: |
    .:53 {
        errors
        health {
            lameduck 5s
        }
        ready
        kubernetes cluster.local in-addr.arpa ip6.arpa {
            pods insecure
            fallthrough in-addr.arpa ip6.arpa
            ttl 30
        }
        prometheus :9153
        forward . 8.8.8.8 8.8.4.4 1.1.1.1 {
            max_concurrent 1000
        }
        cache 30
        loop
        reload
        loadbalance
    }
'

# 重启CoreDNS
kubectl rollout restart deployment/coredns -n kube-system

# 验证
kubectl get pods -n kube-system -l k8s-app=kube-dns

ubuntu@vnic1:~$ kubectl get pods -n kube-system -l k8s-app=kube-dns
NAME                       READY   STATUS    RESTARTS   AGE
coredns-66f779496c-gc8wg   0/1     Pending   0          11m
coredns-7888bdfbf9-nxv2h   0/1     Pending   0          18s
coredns-7888bdfbf9-trp8l   0/1     Pending   0          17s
ubuntu@vnic1:~$ 
```

**完成检查**:

```bash
# 1. 验证集群节点
kubectl get nodes
#   所有节点状态应为NotReady (等待CNI)

# 2. 验证核心组件
kubectl get pods -n kube-system
#   coredns, etcd, kube-apiserver, kube-controller-manager, kube-scheduler 应运行中

# 3. 验证kube-proxy已删除
kubectl get daemonset -n kube-system
#   不应看到kube-proxy

echo "  Kubernetes集群已就绪，可以继续安装Cilium"
```

#### 1.3 配置IAM权限

```bash
# 步骤1: 创建Dynamic Group
# 登录OCI控制台 → Identity → Dynamic Groups → Create Dynamic Group
# 名称: cilium-k8s-nodes
# 规则:
instance.compartment.id = '$COMPARTMENT_OCID'

# 步骤2: 创建Policy
# 登录OCI控制台 → Identity → Policies → Create Policy
# 名称: cilium-oci-ipam-policy
# 在Compartment下添加以下Policy Statements:

cat > ~/cilium-oci-policy.txt <<'EOF'
Allow dynamic-group cilium-k8s-nodes to manage vnics in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to manage vnic-attachments in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to use subnets in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to use private-ips in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to use network-security-groups in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to manage instances in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to inspect compartments in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to inspect vcns in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to read virtual-network-family in compartment <YOUR_COMPARTMENT_NAME>
EOF


```

> **权限说明**:
> | 权限 | 用途 | 必需 |
> |------|------|------|
> | `manage vnics` | 创建/更新 VNIC | ✅ |
> | `manage vnic-attachments` | 将 VNIC 附加到实例 | ✅ |
> | `use subnets` | 在子网中创建 VNIC | ✅ |
> | `use private-ips` | 为 Pod 分配 IP | ✅ |
> | `use network-security-groups` | 关联 NSG 到 VNIC | 可选 |
> | `manage instances` | VNIC attachment 需要对实例的操作权限 | ✅ |
> | `inspect compartments` | 查询 Compartment 信息 | ✅ |
> | `inspect vcns` | 查询 VCN 配置 | ✅ |
> | `read virtual-network-family` | 读取网络资源 | ✅ |

##### 推荐: VCN级别权限隔离 (限制 manage instances 范围)

**客户关注点**: `manage instances` 权限过大，可能影响到 Compartment 内的其他实例。

**解决方案**: 使用 `where` 子句将权限限制到特定 VCN 内的实例：

```bash
# VCN级别权限隔离 Policy 模板
# 将 <YOUR_VCN_OCID> 替换为您的 VCN OCID

cat > ~/cilium-oci-policy-vcn-scoped.txt <<'EOF'
# ============================================
# VCN 级别权限隔离 - 推荐配置
# ============================================

# VNIC 管理 - 仅限指定 VCN
Allow dynamic-group cilium-k8s-nodes to manage vnics in compartment <YOUR_COMPARTMENT_NAME>
  where target.vcn.id = '<YOUR_VCN_OCID>'

# VNIC Attachment 管理 - 仅限指定 VCN
Allow dynamic-group cilium-k8s-nodes to manage vnic-attachments in compartment <YOUR_COMPARTMENT_NAME>
  where target.vcn.id = '<YOUR_VCN_OCID>'

# Subnet 使用 - 仅限指定 VCN
Allow dynamic-group cilium-k8s-nodes to use subnets in compartment <YOUR_COMPARTMENT_NAME>
  where target.vcn.id = '<YOUR_VCN_OCID>'

# Private IP 使用 - 仅限指定 VCN
Allow dynamic-group cilium-k8s-nodes to use private-ips in compartment <YOUR_COMPARTMENT_NAME>
  where target.vcn.id = '<YOUR_VCN_OCID>'

# NSG 使用 - 仅限指定 VCN
Allow dynamic-group cilium-k8s-nodes to use network-security-groups in compartment <YOUR_COMPARTMENT_NAME>
  where target.vcn.id = '<YOUR_VCN_OCID>'

# ============================================
# Instance 权限隔离方案 (选择其一)
# ============================================

# 方案A: 限制到 Dynamic Group 内的实例 (最严格，推荐)
# 只允许操作属于该 Dynamic Group 的实例自身
Allow dynamic-group cilium-k8s-nodes to manage instances in compartment <YOUR_COMPARTMENT_NAME>
  where request.instance.id = target.instance.id

# 方案B: 限制到特定 VCN 内的实例
# 注意：此方案需要实例的 VNIC 在指定 VCN 内
# Allow dynamic-group cilium-k8s-nodes to manage instances in compartment <YOUR_COMPARTMENT_NAME>
#   where target.vcn.id = '<YOUR_VCN_OCID>'

# 方案C: 使用 Tag 限制 (需要先给 K8s 节点打 Tag)
# Allow dynamic-group cilium-k8s-nodes to manage instances in compartment <YOUR_COMPARTMENT_NAME>
#   where target.resource.tag.<TagNamespace>.<TagKey> = '<TagValue>'

# ============================================
# 只读权限 - 保持 Compartment 级别
# ============================================
Allow dynamic-group cilium-k8s-nodes to inspect compartments in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to inspect vcns in compartment <YOUR_COMPARTMENT_NAME>
Allow dynamic-group cilium-k8s-nodes to read virtual-network-family in compartment <YOUR_COMPARTMENT_NAME>
EOF

# 获取VCN OCID
oci network vcn list \
  --compartment-id $COMPARTMENT_OCID \
  --query 'data[].{name:"display-name", id:id}' \
  --auth instance_principal
```

> **⚠️ 重要提示**:
> 1. `manage instances` 权限是 VNIC attachment 操作所必需的
> 2. 使用 `where` 子句可以有效限制权限范围
> 3. **方案A** (限制到 Dynamic Group 内的实例) 是最安全的选择
> 4. 请在测试环境验证后再应用到生产环境

##### 验证权限配置

```bash
# 测试 VNIC 操作权限
oci network vnic list \
  --compartment-id $COMPARTMENT_OCID \
  --auth instance_principal

# 测试实例读取权限  
oci compute instance get \
  --instance-id $(curl -s http://169.254.169.254/opc/v1/instance/id) \
  --auth instance_principal

# 如果返回结果，说明权限配置正确
```

### 阶段2: 节点准备 (30分钟)

#### 2.1 在所有节点上安装必要工具

```bash
# 在每个节点上执行
#sudo yum install -y oci-cli jq curl
bash -c "$(curl -L https://raw.githubusercontent.com/oracle/oci-cli/master/scripts/install/install.sh)"
source ~/.bashrc
oci -v
sudo apt update
sudo apt install -y jq curl
oci iam region list --auth instance_principal


# 验证OCI CLI
oci --version
# 验证权限
ssh <worker-node-ip>
oci iam region list --auth instance_principal
#   应该看到region列表，而不是权限错误
```

#### 2.2 配置Pod网络Subnet

**选择方案A或方案B之一，小米请选择B**  

**方案A: 使用Subnet Tags (推荐 - 灵活且自动化)**

```bash
# 为所有Pod Subnet添加统一的Tag
for subnet in $POD_SUBNET_1_OCID $POD_SUBNET_2_OCID $POD_SUBNET_3_OCID; do
  oci network subnet update \
    --subnet-id $subnet \
    --freeform-tags '{"cilium-pod-network":"yes"}' \
    --force \
    --auth instance_principal
done

# 验证
oci network subnet get \
  --subnet-id $POD_SUBNET_1_OCID \
  --query 'data."freeform-tags"' \
  --auth instance_principal
#   应该看到: {"cilium-pod-network": "yes"}
```

**方案B: 使用Subnet IDs (备选 - 精确控制)**

```bash
# 记录Subnet IDs，稍后在Helm配置中使用 请在OCI控制台中查询或者使用OCI命令查询
echo "Pod Subnet IDs:"
echo "  - $POD_SUBNET_1_OCID"
echo "  - $POD_SUBNET_2_OCID"
echo "  - $POD_SUBNET_3_OCID"
```

#### 2.3 (可选) 配置NSG  注意：NSG未深入测试

```bash
# 创建专用于Pod网络的NSG
NSG_ID=$(oci network nsg create \
  --vcn-id $VCN_OCID \
  --compartment-id $COMPARTMENT_OCID \
  --display-name "cilium-pod-network-nsg" \
  --auth instance_principal \
  --query 'data.id' \
  --raw-output)

echo "Created NSG: $NSG_ID"

# 添加规则: Pod之间互通
oci network nsg rules add \
  --nsg-id $NSG_ID \
  --direction INGRESS \
  --protocol all \
  --source-type NETWORK_SECURITY_GROUP \
  --source $NSG_ID \
  --description "Allow all traffic between Pods" \
  --auth instance_principal

# 添加规则: 允许出网
oci network nsg rules add \
  --nsg-id $NSG_ID \
  --direction EGRESS \
  --protocol all \
  --destination-type CIDR_BLOCK \
  --destination "0.0.0.0/0" \
  --description "Allow Pods to access Internet" \
  --auth instance_principal

# 将NSG关联到Pod Subnet
for subnet in $POD_SUBNET_1_OCID $POD_SUBNET_2_OCID $POD_SUBNET_3_OCID; do
  oci network subnet update \
    --subnet-id $subnet \
    --nsg-ids "[\"$NSG_ID\"]" \
    --auth instance_principal
done
```

### 阶段3: Cilium部署 (60分钟)

#### 3.1 获取Master节点IP

```bash
# 在Master节点上执行
MASTER_NODE_IP=$(kubectl get nodes -o wide | grep master | awk '{print $6}')
echo "Master Node IP: $MASTER_NODE_IP"

# 或者手动查看
kubectl get nodes -o wide
# 记录下Master节点的INTERNAL-IP
ubuntu@vnic1:~$ kubectl get nodes -o wide
NAME            STATUS     ROLES           AGE   VERSION    INTERNAL-IP   EXTERNAL-IP   OS-IMAGE             KERNEL-VERSION      CONTAINER-RUNTIME
ash-cilium-w1   NotReady   <none>          19m   v1.28.15   10.0.5.3      <none>        Ubuntu 24.04.2 LTS   6.8.0-1028-oracle   containerd://2.2.0
ash-cilium-w2   NotReady   <none>          19m   v1.28.15   10.0.5.4      <none>        Ubuntu 24.04.2 LTS   6.8.0-1028-oracle   containerd://2.2.0
vnic1           NotReady   control-plane   27m   v1.28.15   10.0.5.2      <none>        Ubuntu 24.04.2 LTS   6.8.0-1028-oracle   containerd://2.2.0
ubuntu@vnic1:~$ 
```

#### 3.2 安装Helm工具

Helm是Kubernetes的包管理工具，用于部署和管理Cilium。如果你的系统尚未安装Helm，请按以下步骤安装：

**方式1: 使用官方安装脚本 (推荐)**

```bash
# 下载并执行Helm安装脚本
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# 验证安装
helm version
# 期望输出: version.BuildInfo{Version:"v3.x.x", ...}
version.BuildInfo{Version:"v3.19.3", GitCommit:"0707f566a3f4ced24009ef14d67fe0ce69db4be9", GitTreeState:"clean", GoVersion:"go1.24.10"}
```

**方式2: 使用包管理器**

```bash
# Ubuntu/Debian
curl https://baltocdn.com/helm/signing.asc | gpg --dearmor | sudo tee /usr/share/keyrings/helm.gpg > /dev/null
sudo apt-get install apt-transport-https --yes
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/helm.gpg] https://baltocdn.com/helm/stable/debian/ all main" | sudo tee /etc/apt/sources.list.d/helm-stable-debian.list
sudo apt-get update
sudo apt-get install helm

# CentOS/RHEL/Oracle Linux
sudo yum install -y helm

# macOS (如果在Mac上操作)
brew install helm
```

**方式3: 手动下载二进制文件**

```bash
# 下载Helm二进制文件
HELM_VERSION="v3.14.0"
curl -LO https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz

# 解压
tar -zxvf helm-${HELM_VERSION}-linux-amd64.tar.gz

# 移动到PATH
sudo mv linux-amd64/helm /usr/local/bin/helm

# 清理
rm -rf linux-amd64 helm-${HELM_VERSION}-linux-amd64.tar.gz

# 验证
helm version
```

**验证Helm安装成功**:

```bash
# 检查版本
helm version

# 测试Helm与Kubernetes集群的连接
helm list -A
# 应该能正常执行（即使返回空列表也说明连接成功）

echo " Helm安装完成，可以继续部署Cilium"
```

#### 3.3 准备Helm Values文件

```bash
# 根据你的Subnet发现方案，准备一份配置文件。
# 以下是一个统一的模板，请根据你的选择（方案A或方案B）进行调整。

cat > ~/cilium-oci-values.yaml <<EOF
# =====================================================
# Cilium OCI IPAM 配置文件
# 版本: v1.15.2 (OCI定制版)
# Oracle SE HUB 20251212
# =====================================================

# 0. 镜像配置 (必须修改为你编译的镜像)
# 注意: 镜像版本号必须与编译时指定的 DOCKER_IMAGE_TAG 一致
image:
  repository: sin.ocir.io/sehubjapacprod/munger/cilium
  tag: cilium-oci-1211b   # 修改为你的Agent镜像版本
  useDigest: false
  pullPolicy: IfNotPresent

imagePullSecrets:
  - name: oci-registry-secret  # 如使用私有Registry，需提前创建此Secret或者注释

# 1. IPAM 核心配置
# oci: 使用OCI的IPAM模式，自动管理辅助VNIC和私有IP。
# preAllocate: 预先在每个节点上分配8个IP地址。这可以显著提高Pod启动速度。
#   注意: 此值不应为0。更多信息请参见文末的FAQ。
# clusterPoolIPv4PodCIDRList: 设置为你的VCN CIDR，Cilium将在此范围内管理IP。
ipam:
  mode: oci
  preAllocate: 8
  operator:
    clusterPoolIPv4PodCIDRList:
      - "10.0.0.0/16"

# 2. OCI 驱动配置
# useInstancePrincipal: 推荐，使用实例凭证进行OCI API认证，无需手动配置密钥。
oci:
  enabled: true
  useInstancePrincipal: true
  vcnID: "ocid1.vcn.oc1.iad.amaaaaaaak7gbriaizho7fv65iaqrnhdc3vfle6jiv2sgsswpjnpgjrdcm3q"

  # --- 方案A: 使用Subnet Tags(推荐) ---
  # Cilium将自动发现在指定VCN下带有此标签的子网，并用于分配Pod IP。
  # 如果使用此方案，请确保下面的 "subnetIDs" 部分被注释掉。
  #subnetTags:
  #  cilium-pod-network: "yes"

  # --- 方案B: 使用Subnet IDs (精确控制) ---
  # 直接指定用于分配Pod IP的子网OCID列表。
  # 如果使用此方案，请确保上面的 "subnetTags" 部分被注释掉。
    subnetIDs:
      - "ocid1.subnet.oc1.iad.aaaaaaaanunstijyowi32jjpfb4kihw6frohqazgj6pzhxxklaieyebqbcyq"
      - "ocid1.subnet.oc1.iad.aaaaaaaa76gazayv4mmyzbajqi3nitehxltd23rpiiocmmltqynw2f5m7jxq"
      - "ocid1.subnet.oc1.iad.aaaaaaaa7gxo2zdqthpdqbgeeguvzossbbntoypf6hy7iwwrm3wgvrolkv4a"

# 3. Operator 配置 (必须配置正确的镜像)
# operator.replicas: 建议至少为2，以实现高可用。
# 
# 重要说明：
# Helm 模板会自动将上面的 oci.subnetIDs 和 oci.subnetTags 渲染到 ConfigMap 中，
# Operator 启动时会自动从 ConfigMap 读取这些配置 (--config-dir=/tmp/cilium/config-map)。
# 因此，不需要在 extraArgs 中重复配置 --subnet-ids-filter 或 --subnet-tags-filter！
#
operator:
  replicas: 2
  image:
    repository: sin.ocir.io/sehubjapacprod/munger/operator-oci
    tag: cilium-oci-1211a   # 修改为你的Operator镜像版本
    useDigest: false
    pullPolicy: IfNotPresent
    override: sin.ocir.io/sehubjapacprod/munger/operator-oci:cilium-oci-1211a
  extraArgs:
    - --oci-vcn-id=ocid1.vcn.oc1.iad.amaaaaaaak7gbriaizho7fv65iaqrnhdc3vfle6jiv2sgsswpjnpgjrdcm3q
    - --oci-use-instance-principal=true


# 4. 网络与 eBPF 配置
# tunnel: disabled: 启用OCI原生路由模式，性能更优。
# kubeProxyReplacement: strict: 使用eBPF完全替代kube-proxy，提供更高效的服务路由。
# k8sServiceHost/Port: 指向Kubernetes API Server的地址和端口。
tunnel: disabled
kubeProxyReplacement: strict
k8sServiceHost: "10.0.5.2"
k8sServicePort: 6443

# 5. 可观测性配置 (可选，但推荐)
prometheus:
  enabled: true
  serviceMonitor:
    enabled: true

hubble:
  enabled: true
  relay:
    enabled: true
  ui:
    enabled: true
EOF
```

#### 3.4 准备Cilium镜像

  **重要提示**: Cilium OCI IPAM版本需要手工编译打包，无法直接从官方仓库安装。

**步骤1: 在开发节点上编译镜像**

```bash
# 1. 克隆OCI定制版本代码
git clone https://github.com/iafboy/oci_cilium.git
cd oci_cilium
git checkout feature/oci-fork

# 2. 编译Cilium Agent镜像
make DOCKER_REGISTRY=sin.ocir.io/sehubjapacprod \
     DOCKER_DEV_ACCOUNT=munger \
     DOCKER_IMAGE_TAG=cilium-oci-1211b \
     docker-cilium-image

# 等待编译完成（约3-5分钟）
# 输出: sin.ocir.io/sehubjapacprod/munger/cilium:cilium-oci-1211b

# 3. 编译Cilium Operator OCI镜像
make DOCKER_REGISTRY=sin.ocir.io/sehubjapacprod \
     DOCKER_DEV_ACCOUNT=munger \
     DOCKER_IMAGE_TAG=cilium-oci-1211a \
     docker-operator-oci-image

# 等待编译完成（约3-5分钟）
# 输出: sin.ocir.io/sehubjapacprod/munger/operator-oci:cilium-oci-1211a

# 4. 推送镜像到Registry
docker push sin.ocir.io/sehubjapacprod/munger/cilium:cilium-oci-1211b
docker push sin.ocir.io/sehubjapacprod/munger/operator-oci:cilium-oci-1211a
```
## 生产环境建议 从开发环境导出镜像，传输到新环境 (推荐，离线部署)
**步骤: 导出并传输镜像**

```bash
docker images | grep -E "cilium|operator-oci" | head -20

mkdir -p /tmp/cilium-images 
cd /tmp/cilium-images 
docker save sin.ocir.io/sehubjapacprod/munger/cilium:cilium-oci-1211b -o cilium-agent-1211b.tar 
docker save sin.ocir.io/sehubjapacprod/munger/operator-oci:cilium-oci-1211a -o operator-oci-1211a.tar 
ls -lh /tmp/cilium-images/

scp *.tar 129.213.40.168:/tmp ## 新环境 Master 节点 IP

**步骤: 在新环境 (控制节点/master) 上导入镜像**
# SSH 到新环境 Master 节点
ssh ubuntu@129.213.40.168

# 导入镜像到 containerd (使用 k8s.io 命名空间)
sudo ctr -n k8s.io images import /tmp/cilium-agent-1211b.tar
sudo ctr -n k8s.io images import /tmp/operator-oci-1211a.tar

# 验证镜像已导入
sudo ctr -n k8s.io images ls | grep -E "cilium|operator"

ubuntu@vnic1:/tmp$ sudo ctr -n k8s.io images import /tmp/cilium-agent-1211b.tar
sin.ocir.io/sehubjapacprod/munger/cilium        saved
application/vnd.oci.image.manifest.v1+json sha256:e3461f6132ec691adf7a38bce5d8746e561d5184a37abacee40471330995678f
Importing       elapsed: 13.8s  total:   0.0 B  (0.0 B/s)
ubuntu@vnic1:/tmp$ sudo ctr -n k8s.io images import /tmp/operator-oci-1211a.tar
sin.ocir.io/sehubjapacprod/munger/operat        saved
application/vnd.oci.image.manifest.v1+json sha256:4096452b2a34a405e68d94ce809d5d3ac94ceb33a1fd497658f495c4f2adc202
Importing       elapsed: 1.9 s  total:   0.0 B  (0.0 B/s)
ubuntu@vnic1:/tmp$ sudo ctr -n k8s.io images ls | grep -E "cilium|operator"
sin.ocir.io/sehubjapacprod/munger/cilium:cilium-oci-1211b                                                                               application/vnd.oci.image.manifest.v1+json                sha256:e3461f6132ec691adf7a38bce5d8746e561d5184a37abacee40471330995678f 565.5 MiB linux/amd64                                                                   io.cri-containerd.image=managed                                 
sin.ocir.io/sehubjapacprod/munger/operator-oci:cilium-oci-1211a                                                                         application/vnd.oci.image.manifest.v1+json                sha256:4096452b2a34a405e68d94ce809d5d3ac94ceb33a1fd497658f495c4f2adc202 95.3 MiB  linux/amd64                                                                   io.cri-containerd.image=managed                                 
ubuntu@vnic1:/tmp$ 

# 在 Master 节点上，传输到 Worker 节点
scp /tmp/*.tar ubuntu@ash-cilium-w1:/tmp/
scp /tmp/*.tar ubuntu@ash-cilium-w2:/tmp/
# 然后在每个 Worker 节点上执行导入:
 sudo ctr -n k8s.io images import /tmp/cilium-agent-1211b.tar
sudo ctr -n k8s.io images import /tmp/operator-oci-1211a.tar

# 清理临时文件
rm -f /tmp/*.tar
```

**步骤2: 安装 Cilium CRD(离线环境必须)**

> **重要**: Helm Chart 不会自动安装所有CRD。在离线环境或首次安装时，必须手动安装CRD，否则会出现 `the server could not find the requested resource (get ciliumnodes.cilium.io)` 错误。

```bash
# 在开发环境打包CRD
cd /path/to/oci_cilium
tar -czvf /tmp/cilium-crds.tar.gz -C pkg/k8s/apis/cilium.io/client crds

# 传输到新环境 Master节点
scp /tmp/cilium-crds.tar.gz ubuntu@<新环境IP>:/tmp/

# 在新环境解压并安装
ssh ubuntu@<新环境IP>
cd /tmp && tar -xzvf cilium-crds.tar.gz
kubectl apply -f /tmp/crds/v2/
kubectl apply -f /tmp/crds/v2alpha1/

# 验证 CRD 安装成功
kubectl get crd | grep cilium
# 应该看到 22+ 个 Cilium CRD，包括:
# - ciliumnodes.cilium.io
# - ciliumendpoints.cilium.io
# - ciliumnetworkpolicies.cilium.io
# - 等等...
```

**步骤3: 打包并传输 Helm Chart (离线环境)**

```bash
# 在开发环境打包 Chart
cd /path/to/oci_cilium
tar -czvf /tmp/cilium-chart.tar.gz -C install/kubernetes cilium

# 传输到新环境
scp /tmp/cilium-chart.tar.gz ubuntu@<新环境IP>:/tmp/

# 在新环境解压
ssh ubuntu@<新环境IP>
sudo mkdir -p /opt/helm-charts
sudo tar -xzvf /tmp/cilium-chart.tar.gz -C /opt/helm-charts/
ls -la /opt/helm-charts/cilium/
```

**步骤4: 使用本地Chart安装Cilium**

```bash
# 安装Cilium（使用本地Chart路径）
helm install cilium /opt/helm-charts/cilium \
  --namespace kube-system \
  --values ~/cilium-oci-values.yaml

# 等待Pods启动
echo "等待Cilium Pods启动..."
kubectl wait --for=condition=ready pod -l k8s-app=cilium -n kube-system --timeout=300s

# 检查状态
kubectl get pods -n kube-system -l k8s-app=cilium
kubectl get pods -n kube-system -l name=cilium-operator
```

**说明**:
- 必须使用 `docker-operator-oci-image` 编译Operator（不是 `docker-operator-image`）
- 镜像版本号可以自定义（例如：`cilium-oci-1211b`）
- 安装时使用 `./install/kubernetes/cilium` 本地Chart路径
- 特别注意，不能使用 `helm repo add cilium https://helm.cilium.io/`（官方Chart不支持OCI IPAM）

### 阶段4: 部署后验证 (30分钟)

#### 4.1 验证Cilium状态

```bash
# 检查Cilium Agent
kubectl get pods -n kube-system -l k8s-app=cilium -o wide

# 检查Cilium Operator
kubectl get pods -n kube-system -l name=cilium-operator -o wide

# 检查CiliumNode资源
kubectl get ciliumnode
```

#### 4.2 验证配置生效

```bash
# 验证Subnet配置 - 从ConfigMap读取
kubectl get configmap cilium-config -n kube-system -o yaml | grep -E "subnet-tags-filter|subnet-ids-filter"

# 方案A应该看到: subnet-tags-filter: '{"cilium-pod-network":"yes"}'
# 方案B应该看到: subnet-ids-filter: "ocid1.subnet...,ocid1.subnet..."

# 验证Operator日志
kubectl logs -n kube-system deployment/cilium-operator --tail=50 | grep -E "subnet-tags-filter|subnet-ids-filter|Subnet included"
```

#### 4.3 创建测试Pod

```bash
# 创建测试命名空间
kubectl create namespace test-pods

# 创建分布在不同节点的测试Pod
cat << 'EOF' | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: test-pod-1
  namespace: test-pods
  labels:
    app: test
spec:
  containers:
  - name: alpine
    image: alpine:latest
    command: ['sleep', '3600']
  nodeSelector:
    kubernetes.io/hostname: <worker-node-1>
---
apiVersion: v1
kind: Pod
metadata:
  name: test-pod-2
  namespace: test-pods
  labels:
    app: test
spec:
  containers:
  - name: alpine
    image: alpine:latest
    command: ['sleep', '3600']
  nodeSelector:
    kubernetes.io/hostname: <worker-node-2>
EOF

# 等待Pod运行
kubectl wait --for=condition=ready pod -l app=test -n test-pods --timeout=120s

# 检查Pod IP (应该来自VCN的Pod Subnet)
kubectl get pods -n test-pods -o wide

# 示例输出:
# NAME         READY   STATUS    IP           NODE            
test-pods     test-pod-1                         1/1     Running            3 (27m ago)     3h27m   10.0.5.85    ash-cilium-w1   <none>           <none>
test-pods     test-pod-2                         1/1     Running            3 (27m ago)     3h27m   10.0.5.152   ash-cilium-w2   <none>           <none>
test-pods     test-pod-3                         1/1     Running            3 (26m ago)     3h26m   10.0.5.66    vnic1           <none>           <none>        
```

#### 4.4 验证网络连通性

```bash
# Pod to Pod (跨节点)
kubectl exec -n test-pods test-pod-1 -- ping -c 3 10.0.5.152
# 示例输出:
# PING 10.0.5.152 (10.0.5.152): 56 data bytes
# 64 bytes from 10.0.5.152: seq=0 ttl=62 time=0.493 ms
# 64 bytes from 10.0.5.152: seq=1 ttl=62 time=0.402 ms
# 64 bytes from 10.0.5.152: seq=2 ttl=62 time=0.413 ms
# --- 10.0.5.152 ping statistics ---
# 3 packets transmitted, 3 packets received, 0% packet loss  

# DNS解析测试
kubectl exec -n test-pods test-pod-1 -- nslookup kubernetes.default.svc.cluster.local
# 示例输出:
# Server:         10.96.0.10
# Address:        10.96.0.10:53
# Name:   kubernetes.default.svc.cluster.local
# Address: 10.96.0.1 
```

#### 4.5 验证VNIC创建和Subnet使用

```bash
# 查看CiliumNode的VNIC信息
kubectl get ciliumnode -o yaml | grep -A 20 "vnics:"

# 或者查看特定节点
NODE_NAME=$(kubectl get nodes -o jsonpath='{.items[1].metadata.name}')
kubectl get ciliumnode $NODE_NAME -o jsonpath='{.status.oci.vnics}' | jq
# 应该看到至少1个VNIC (主VNIC)
```

#### 4.6 (可选) 访问Hubble UI

```bash
# 端口转发Hubble UI
kubectl port-forward -n kube-system svc/hubble-ui 12000:80 &

# 在浏览器中访问
echo "Hubble UI: http://localhost:12000"
#  应该能看到网络拓扑图
```



---

## 功能验证

### 验证清单

#### 1. 验证Cilium Agent启动

```bash
kubectl get pods -n kube-system -l k8s-app=cilium

# 期望输出：所有Pods Running
ubuntu@vnic1:~$ kubectl get pods -n kube-system -l k8s-app=cilium
NAME           READY   STATUS    RESTARTS   AGE
cilium-9bb9k   1/1     Running   0          99m
cilium-hdd85   1/1     Running   0          99m
cilium-nx6wz   1/1     Running   0          99m
```

#### 2. 验证Operator启动

```bash
kubectl get pods -n kube-system -l name=cilium-operator

# 期望输出：2个Pods Running（如果配置了replicas: 2）
ubuntu@vnic1:~$ kubectl get pods -n kube-system -l name=cilium-operator
NAME                               READY   STATUS    RESTARTS   AGE
cilium-operator-74b88b4dcf-bddwk   1/1     Running   0          60m
cilium-operator-74b88b4dcf-w9jh5   1/1     Running   0          99m
```

#### 3. 验证CiliumNode状态

```bash
kubectl get ciliumnode

# 期望输出
ubuntu@vnic1:~$ kubectl get ciliumnode
NAME            CILIUMINTERNALIP   INTERNALIP   AGE
ash-cilium-w1   10.0.5.244         10.0.5.3     3h51m
ash-cilium-w2   10.0.5.17          10.0.5.4     3h51m
vnic1           10.0.5.121         10.0.5.2     3h51m

# 查看详细信息
kubectl get ciliumnode cilium-w1 -o yaml
```

检查关键字段：
```yaml
status:
  oci:
    vcnID: "ocid1.vcn..."
    vnics:
      ocid1.vnic.oc1...(主VNIC):
        subnet:
          cidr: "10.0.0.0/24"
        allocated-ips: 3
        available-ips: 29
        ...... 
```

#### 4. 验证Subnet Tags配置（如果使用）

```bash
# 检查Operator日志
kubectl logs -n kube-system deployment/cilium-operator | grep subnet-tags-filter

#   应该看到
# --subnet-tags-filter='cilium-pod-network=yes'

#   如果看到空的，说明配置有问题
# --subnet-tags-filter=''
```

#### 5. 创建测试Pod

```bash
# 创建测试Deployment
kubectl create deployment test-nginx --image=nginx --replicas=3

# 等待Pods运行
kubectl wait --for=condition=ready pod -l app=test-nginx --timeout=60s

# 检查Pod IP（应该来自VCN subnet）
kubectl get pods -l app=test-nginx -o wide

# 期望输出：IP地址在10.0.x.x范围内
# NAME                         READY   STATUS    IP          NODE
# test-nginx-xxx-yyy           1/1     Running   10.0.1.5    cilium-w1
# test-nginx-xxx-zzz           1/1     Running   10.0.1.6    cilium-w2
```

#### 6. 验证网络连通性

```bash
# Pod to Pod (跨节点)
POD1=$(kubectl get pods -l app=test-nginx -o jsonpath='{.items[0].metadata.name}')
POD2_IP=$(kubectl get pods -l app=test-nginx -o jsonpath='{.items[1].status.podIP}')

kubectl exec $POD1 -- ping -c 3 $POD2_IP

#   期望：3 packets transmitted, 3 received, 0% packet loss
```

```bash
# Pod to Internet
kubectl exec $POD1 -- ping -c 3 8.8.8.8

#   期望：3 packets transmitted, 3 received, 0% packet loss
```

```bash
# Pod to Service
kubectl create service clusterip test-nginx --tcp=80:80

kubectl exec $POD1 -- curl -s http://test-nginx | head -5

#   期望：看到Nginx欢迎页面
```

#### 7. 验证自动VNIC创建（Subnet Tags）

```bash
# 创建大量Pod触发VNIC创建
kubectl create deployment test-scale --image=busybox --replicas=50 -- sleep 3600

# 监控VNIC创建
watch kubectl get ciliumnode cilium-w1 -o jsonpath='{.status.oci.vnics}' | jq 'length'

# 期望：看到VNIC数量从2增加到3（或更多）
```

#### 8. 验证多子网VNIC分配（subnet-ids-filter 功能验证）

> **适用版本**: oci-1213-fix 或更高版本

当配置了 `oci.subnetIDs` 限制 Pod 子网范围时，需要验证 VNIC 只在白名单子网中创建。

**8.1 验证 Operator 日志中的子网过滤**:
```bash
kubectl logs -n kube-system deployment/cilium-operator | grep -E "Subnet filtering|Subnet included|subnet-ids-filter"

# 期望输出:
# level=info msg="Applying subnet-ids-filter to cached subnets" subnetIDsFilter="[ocid1.subnet...sub5 ocid1.subnet...sub6 ocid1.subnet...sub7]"
# level=info msg="Subnet included in whitelist" subnetCIDR=10.0.5.0/24 subnetID=ocid1.subnet...
# level=info msg="Subnet included in whitelist" subnetCIDR=10.0.6.0/24 subnetID=ocid1.subnet...
# level=info msg="Subnet included in whitelist" subnetCIDR=10.0.7.0/24 subnetID=ocid1.subnet...
# level=info msg="Subnet filtering applied successfully" filterCount=3 totalSubnets=3
```

**8.2 验证 VNIC 只在白名单子网创建**:
```bash
# 检查每个节点的 VNIC 子网
for node in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}'); do
    echo "=== $node ==="
    kubectl get ciliumnode $node -o jsonpath='{.status.oci.vnics}' | jq -r 'to_entries[] | "\(.value.subnet.cidr)"'
done

# 期望输出: 所有 CIDR 都在白名单中 (如 10.0.5.0/24, 10.0.6.0/24, 10.0.7.0/24)
# 不应出现未配置的子网 (如 10.0.0.0/24, 10.0.1.0/24)
```

**8.3 大规模测试 - 验证跨子网分配**:
```bash
# 创建100个Pod来触发多VNIC分配
kubectl create namespace scale-test
kubectl create deployment scale-test --image=busybox -n scale-test --replicas=100 -- sleep 3600

# 等待所有Pod运行
kubectl wait --for=condition=ready pod -l app=scale-test -n scale-test --timeout=300s

# 统计Pod IP分布
kubectl get pods -n scale-test -o jsonpath='{range .items[*]}{.status.podIP}{"\n"}{end}' | \
    cut -d. -f1-3 | sort | uniq -c

# 期望输出 (示例):
#   62 10.0.6   <- sub6
#   38 10.0.5   <- sub5
# 所有IP都应该在白名单子网范围内
```

**8.4 验证同子网连通性**:
```bash
# 获取同一子网内的两个Pod
SUBNET="10.0.5"
PODS_IN_SUBNET=$(kubectl get pods -n scale-test -o json | jq -r --arg subnet "$SUBNET" '.items[] | select(.status.podIP | startswith($subnet)) | .metadata.name' | head -2)
POD1=$(echo "$PODS_IN_SUBNET" | head -1)
POD2=$(echo "$PODS_IN_SUBNET" | tail -1)
POD2_IP=$(kubectl get pod -n scale-test $POD2 -o jsonpath='{.status.podIP}')

# 测试连通性
kubectl exec -n scale-test $POD1 -- ping -c 3 $POD2_IP

# 期望: 0% packet loss
```

**8.5 跨子网连通性注意事项**:

> ⚠️ **重要**: 跨子网通信**必须**启用 OCI VNIC 的 "Skip Source/Destination Check"！

**根本原因**：
Cilium OCI IPAM 使用 native routing 模式。Pod 回复数据包可能从任意 VNIC 发出，而 OCI 默认会验证源 IP 必须属于该 VNIC 子网。

**必须配置 - Skip Source/Destination Check**:

方式 1: OCI 控制台
1. 登录 OCI Console → Compute → Instances
2. 选择节点 → Attached VNICs
3. 对每个 VNIC 点击 "Edit"
4. 勾选 **"Skip source/destination check"**
5. 保存

方式 2: OCI CLI
```bash
# 为 VNIC 启用 skip source/dest check
oci network vnic update --vnic-id <vnic-id> --skip-source-dest-check true

# 批量处理所有节点的 VNIC（示例脚本）
for instance in $(oci compute instance list \
    --compartment-id $COMPARTMENT_OCID \
    --lifecycle-state RUNNING \
    --query 'data[*].id' --raw-output | tr ',' '\n'); do
    for vnic_id in $(oci compute vnic-attachment list \
        --compartment-id $COMPARTMENT_OCID \
        --instance-id $instance \
        --query 'data[*]."vnic-id"' --raw-output | tr ',' '\n'); do
        oci network vnic update --vnic-id $vnic_id --skip-source-dest-check true
    done
done
```

方式 3: Terraform（生产环境推荐）
```hcl
resource "oci_core_vnic_attachment" "secondary_vnic" {
  instance_id = oci_core_instance.k8s_node.id
  
  create_vnic_details {
    subnet_id              = var.pod_subnet_id
    skip_source_dest_check = true  # 关键配置
  }
}
```

**其他检查项**（如果仍不通）:

1. **OCI Security List / NSG 规则**: 确保允许子网间的 ICMP 和必要的 TCP/UDP 流量
   ```bash
   # 查看当前 Security List 规则
   oci network security-list list --vcn-id <vcn-id> --compartment-id <compartment-id>
   
   # 添加允许子网间通信的入站规则
   oci network security-list update --security-list-id <security-list-id> \
     --ingress-security-rules '[{
       "source": "10.0.0.0/16",
       "protocol": "all",
       "isStateless": false
     }]'
   ```

2. **节点 iptables 规则**: 如果 OS 有默认 REJECT 规则
   ```bash
   # 添加允许 Pod 子网通信的规则
   sudo iptables -I INPUT -s 10.0.5.0/24 -j ACCEPT
   sudo iptables -I INPUT -s 10.0.6.0/24 -j ACCEPT
   ```

3. **陈旧 Policy Routing 规则**: 升级后可能有遗留
   ```bash
   # 检查并清理
   ip rule list | grep "from 10.0"
   ```

**实际测试结果 (2025年12月14日验证)**:
- 同子网 Pod 通信: 正常 (0% packet loss)
- 跨子网 Pod 通信: 正常 (启用 Skip Source/Dest Check 后)


---

## 常见问题

### Q1: 为什么需要配置两处（oci.subnetTags + operator.extraArgs）？

**A**: Cilium的架构设计决定的。

- **Agent (DaemonSet)** 读取ConfigMap中的`oci.*`配置
- **Operator (Deployment)** 只读取自己的命令行参数（`operator.extraArgs`）

两个组件是独立的进程，配置不会自动传递。

**解决方案**: 必须同时配置两处：

```yaml
oci:
  subnetTags:
    cilium-pod-network: "yes"  # 配置1

operator:
  extraArgs:
    - --subnet-tags-filter=cilium-pod-network=yes  # 配置2（实际生效）
```

### Q2: 为什么推荐使用/24 Subnet？

**A**: 如选择/28 Subnet太小，容易触发多次VNIC创建。

| Subnet大小 | 总IP | 可用IP | 说明 |
|-----------|------|--------|------|
| /28 | 16 | 13 |   太小，容易耗尽 |
| /24 | 256 | 251 |   推荐，适合生产 |
| /20 | 4096 | 4091 |   大型集群 |

**实际案例**: 在测试中，使用/28 Subnet导致创建了2个VNIC而不是1个，因为：
- Cilium surge allocation想一次分配14个IP
- /28只有13个可用IP
- 第一次失败 → 创建VNIC1
- 第二次失败 → 创建VNIC2

### Q3: 如何查看有多少个VNIC被创建？

```bash
# 方式1: 通过CiliumNode
kubectl get ciliumnode <node-name> -o jsonpath='{.status.oci.vnics}' | jq 'length'

# 方式2: 通过CiliumNode详细信息
kubectl get ciliumnode <node-name> -o jsonpath='{.status.oci.vnics}' | jq -r 'keys[]'

# 方式3: 在节点上查看
ip addr show | grep "^[0-9]" | grep -v "lo:"
```

### Q4: Pod一直处于ContainerCreating状态

**可能原因**:

1. **IP地址池耗尽**
   ```bash
   # 检查VNIC IP使用情况
   kubectl get ciliumnode <node> -o jsonpath='{.status.oci.vnics}' | jq
   
   # 查看allocated-ips vs available-ips
   ```

2. **IAM权限不足**
   ```bash
   # 测试权限
   oci iam region list --auth instance_principal
   
   # 如果失败，检查Dynamic Group和Policy
   ```

3. **Subnet Tags配置错误**
   ```bash
   # 验证Operator配置
   kubectl logs -n kube-system deployment/cilium-operator | grep subnet-tags-filter
   
   # 应该看到 --subnet-tags-filter='cilium-pod-network=yes'
   ```

### Q5: 如何回滚Cilium？

```bash
# 查看历史版本
helm history cilium -n kube-system

# 回滚到上一个版本
helm rollback cilium -n kube-system

# 或回滚到特定版本
helm rollback cilium 3 -n kube-system
```

### Q6: 如何升级Cilium配置？

```bash
# 进入OCI Cilium代码目录
cd /path/to/oci_cilium

# 方式1: 使用--reuse-values
helm upgrade cilium ./install/kubernetes/cilium \
  --namespace kube-system \
  --reuse-values \
  --set newOption=newValue

# 方式2: 使用values文件
helm upgrade cilium ./install/kubernetes/cilium \
  --namespace kube-system \
  -f ~/cilium-oci-values.yaml
```

  **注意**: 
- 必须使用本地Chart路径 `./install/kubernetes/cilium`
- `--reuse-values`会保留当前所有配置，`-f`会覆盖values

### Q7: Ubuntu 24.04 + Docker 29.x 初始化集群失败，kubelet无法启动

**错误现象**:
```
[kubelet-check] It seems like the kubelet isn't running or healthy.
The HTTP call equal to 'curl -sSL http://localhost:10248/healthz' failed with error: connection refused
```

**根本原因**:
1. **Kubernetes 1.24+ 已移除 Dockershim**：不再原生支持 Docker 作为容器运行时
2. **cgroup 驱动不匹配**：Docker 默认使用 `cgroupfs`，kubelet 期望 `systemd`
3. **Docker 版本过新**：K8s 1.21.x 只验证过 Docker 20.10

**解决方案**:

**方案1 (推荐): 使用 containerd 替代 Docker**

这是目前行业最佳实践，请参考文档中"步骤1: 环境准备"的 containerd 配置。

**方案2: 如果必须使用 Docker (不推荐)**

```bash
# 1. 安装 cri-dockerd (Docker与K8s的桥接器)
wget https://github.com/Mirantis/cri-dockerd/releases/download/v0.3.8/cri-dockerd_0.3.8.3-0.ubuntu-jammy_amd64.deb
sudo dpkg -i cri-dockerd_0.3.8.3-0.ubuntu-jammy_amd64.deb

# 2. 配置Docker使用systemd cgroup驱动
sudo mkdir -p /etc/docker
cat <<EOF | sudo tee /etc/docker/daemon.json
{
  "exec-opts": ["native.cgroupdriver=systemd"],
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "100m"
  },
  "storage-driver": "overlay2"
}
EOF

sudo systemctl daemon-reload
sudo systemctl restart docker

# 3. kubeadm init 时指定 cri-dockerd
sudo kubeadm init \
  --kubernetes-version v1.28.2 \
  --pod-network-cidr=10.244.0.0/16 \
  --apiserver-advertise-address=<MASTER_IP> \
  --image-repository registry.aliyuncs.com/google_containers \
  --cri-socket unix:///var/run/cri-dockerd.sock
```

**版本兼容性参考**:

| Ubuntu版本 | 推荐K8s版本 | 推荐容器运行时 | 说明 |
|-----------|-----------|--------------|------|
| 20.04 | 1.25-1.28 | containerd 1.6.x |   稳定 |
| 22.04 | 1.26-1.29 | containerd 1.6.x-1.7.x |   推荐 |
| 24.04 | 1.28-1.30 | containerd 1.7.x-2.x |   推荐 |

### Q8: kubeadm init 时出现 "bridge-nf-call-iptables does not exist" 警告

**解决方法**:

```bash
# 加载内核模块
sudo modprobe br_netfilter

# 永久生效
echo "br_netfilter" | sudo tee /etc/modules-load.d/br_netfilter.conf

# 验证
cat /proc/sys/net/bridge/bridge-nf-call-iptables
# 应该输出: 1
```

### Q9: Kubernetes 1.21.x + containerd 2.x 报错 "unknown service runtime.v1alpha2.RuntimeService"

**错误现象**:
```
E1212 13:28:18.973160 remote_runtime.go:86] "Version from runtime service failed" 
err="rpc error: code = Unimplemented desc = unknown service runtime.v1alpha2.RuntimeService"
```

**根本原因**:
- **containerd 2.x** 只支持 CRI v1 API
- **Kubernetes 1.21-1.25** 使用旧的 CRI v1alpha2 API
- 这是 **API 不兼容**，不是配置问题

**版本兼容性矩阵**:

| Kubernetes版本 | containerd 1.6.x | containerd 1.7.x | containerd 2.x |
|---------------|------------------|------------------|----------------|
| 1.21.x |   兼容 |   需要测试 |   **不兼容** |
| 1.24.x |   兼容 |   兼容 |   **不兼容** |
| 1.26.x |   兼容 |   兼容 |   部分兼容 |
| 1.28.x+ |   兼容 |   兼容 |   兼容 |

**解决方案**:

**方案1 (推荐): 升级 Kubernetes 到 1.28+**
**本次部署最终选择此方案**
```bash
# 1. 清理环境
sudo kubeadm reset -f
sudo rm -rf /etc/cni/net.d /etc/kubernetes $HOME/.kube

# 2. 卸载旧版本
sudo apt-mark unhold kubelet kubeadm kubectl
sudo apt remove -y kubelet kubeadm kubectl

# 3. 添加官方K8s源并安装新版本
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.28/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.28/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list
sudo apt update
sudo apt install -y kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl

# 4. 验证版本
kubeadm version
kubectl version --client

# 5. 重新初始化集群
sudo kubeadm init \
  --kubernetes-version v1.28.15 \
  --pod-network-cidr=10.244.0.0/16 \
  --apiserver-advertise-address=10.0.5.2 \
  --image-repository registry.aliyuncs.com/google_containers \
  --cri-socket unix:///var/run/containerd/containerd.sock
```

**方案2: 降级 containerd 到 1.6.x (保持K8s 1.21)**

```bash
# 1. 停止服务
sudo systemctl stop containerd kubelet

# 2. 卸载新版本 containerd
sudo apt remove -y containerd.io

# 3. 安装旧版本 (1.6.x)
# 查看可用版本: apt-cache madison containerd.io
sudo apt install -y containerd.io=1.6.28-1

# 4. 重新配置
sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml > /dev/null
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml

# 5. 重启服务
sudo systemctl restart containerd
sudo systemctl enable containerd

# 6. 清理并重新初始化
sudo kubeadm reset -f
sudo kubeadm init \
  --kubernetes-version v1.21.3 \
  --pod-network-cidr=10.244.0.0/16 \
  --apiserver-advertise-address=<MASTER_IP> \
  --image-repository registry.aliyuncs.com/google_containers \
  --cri-socket unix:///var/run/containerd/containerd.sock
```

**建议**: 优先选择方案1（升级K8s），因为：
- K8s 1.28+ 长期支持，安全更新更及时
- containerd 2.x 是最新稳定版，性能更好
- 避免使用过时的软件版本

### Q10: crictl 命令报错 "runtime connect using default endpoints"

**错误现象**:
```
WARN[0000] runtime connect using default endpoints: [unix:///var/run/dockershim.sock ...]
FATA[0000] listing containers: rpc error: code = Unavailable desc = connection error
```

**解决方法**: 配置 crictl 使用正确的 runtime endpoint

```bash
# 创建 crictl 配置文件
sudo tee /etc/crictl.yaml <<EOF
runtime-endpoint: unix:///var/run/containerd/containerd.sock
image-endpoint: unix:///var/run/containerd/containerd.sock
timeout: 10
debug: false
EOF

# 验证
sudo crictl info
sudo crictl ps -a
```

### Q11: Helm 安装 Cilium 后报错 "the server could not find the requested resource (get ciliumnodes.cilium.io)"

**错误现象**:
```
level=error msg=k8sError error="Failed to watch *v2.CiliumNode: failed to list *v2.CiliumNode: the server could not find the requested resource (get ciliumnodes.cilium.io)"
```

**根本原因**:
Cilium Helm Chart 在某些情况下不会自动安装 CRD（Custom Resource Definitions），特别是：
- 离线部署环境
- 使用 `--skip-crd-creation` 参数
- Chart 打包不完整

**解决方案**: 手动安装 CRD

```bash
# 1. 在开发环境打包 CRD 文件
cd /path/to/oci_cilium
tar -czvf /tmp/cilium-crds.tar.gz -C pkg/k8s/apis/cilium.io/client crds

# 2. 传输到目标环境
scp /tmp/cilium-crds.tar.gz ubuntu@<目标IP>:/tmp/

# 3. 在目标环境安装
cd /tmp && tar -xzvf cilium-crds.tar.gz
kubectl apply -f /tmp/crds/v2/
kubectl apply -f /tmp/crds/v2alpha1/

# 4. 验证
kubectl get crd | grep cilium | wc -l
# 应该输出 22 或更多

# 5. 重新安装/重启 Cilium
helm uninstall cilium -n kube-system
helm install cilium /opt/helm-charts/cilium --namespace kube-system --values ~/cilium-oci-values.yaml
```

**CRD 文件列表 (v2/)**:
- `ciliumnodes.yaml` - 节点信息
- `ciliumendpoints.yaml` - 端点信息
- `ciliumnetworkpolicies.yaml` - 网络策略
- `ciliumidentities.yaml` - 身份信息
- 等等...

### Q12: Operator 启动报错 "unknown flag: --oci-subnet-ids"

**错误现象**:
```
unknown flag: --oci-subnet-ids
```

**根本原因**:
参数名称错误。正确的参数名是 `--subnet-ids-filter`，不是 `--oci-subnet-ids`。

**解决方案**: 

**推荐方式（无需在 extraArgs 中配置）**：
Helm 模板会自动将 `oci.subnetIDs` 渲染到 ConfigMap 中，Operator 启动时从 ConfigMap 读取配置 (`--config-dir=/tmp/cilium/config-map`)，因此无需在 extraArgs 中配置。

```yaml
# ✅ 推荐配置 - 只需在 oci 部分配置
oci:
  enabled: true
  subnetIDs:
    - "ocid1.subnet.oc1.iad.xxx"
    - "ocid1.subnet.oc1.iad.yyy"

operator:
  extraArgs:
    - --oci-vcn-id=ocid1.vcn.xxx
    - --oci-use-instance-principal=true
    # 不需要配置 --subnet-ids-filter，Helm 会自动处理
```

**备选方式（直接命令行参数）**：
如果因特殊原因需要在 extraArgs 中配置，请使用正确的参数名：

```yaml
# 仅在需要时使用（不推荐）
operator:
  extraArgs:
    - --subnet-ids-filter=ocid1.subnet.oc1.iad.xxx,ocid1.subnet.oc1.iad.yyy
```

**Operator 支持的 OCI 相关参数**:
```
--oci-vcn-id string              VCN OCID
--oci-use-instance-principal     使用 Instance Principal 认证 (默认 true)
--subnet-ids-filter strings      Subnet OCID 列表 (逗号分隔) - 自动从 ConfigMap 读取
--subnet-tags-filter map         Subnet 标签过滤 (k1=v1,k2=v2) - 自动从 ConfigMap 读取
```

### Q13: 配置了 subnetIDs 但 VNIC 仍在其他子网创建

**错误现象**:
配置了 `oci.subnetIDs` 指定只使用特定的 3 个子网，但 Cilium 创建 VNIC 时却使用了不在白名单中的子网。

```yaml
# 配置了以下子网
oci:
  subnetIDs:
    - "ocid1.subnet...sub5"  # 10.0.5.0/24
    - "ocid1.subnet...sub6"  # 10.0.6.0/24
    - "ocid1.subnet...sub7"  # 10.0.7.0/24

# 但实际创建的 VNIC 在 10.0.0.0/24 或 10.0.1.0/24 (不在配置中!)
```

**根本原因**:
旧版本的 Helm Chart 模板没有将 `oci.subnetIDs` 配置写入 ConfigMap，导致 Operator 无法获取子网过滤配置。

**解决方案**: 升级到修复版本 (oci-1213-fix 或更高版本)

1. **检查当前 ConfigMap 是否包含 subnet-ids-filter**:
```bash
kubectl get configmap cilium-config -n kube-system -o yaml | grep subnet-ids-filter
```

2. **如果没有 subnet-ids-filter，需要升级 Helm Chart**:
```bash
# 下载修复版本的 Helm Chart
# 然后执行升级
helm upgrade cilium /opt/helm-charts/cilium \
  --namespace kube-system \
  --values cilium-oci-values.yaml
```

3. **验证修复生效**:
```bash
# 检查 ConfigMap
kubectl get configmap cilium-config -n kube-system -o yaml | grep subnet-ids-filter
# 应该看到: subnet-ids-filter: "ocid1.subnet...,ocid1.subnet...,ocid1.subnet..."

# 检查 Operator 日志
kubectl logs -n kube-system deployment/cilium-operator | grep -E "subnet-ids-filter|Subnet included"
# 应该看到:
# level=info msg="Applying subnet-ids-filter to cached subnets" subnetIDsFilter="[...]"
# level=info msg="Subnet included in whitelist" subnetCIDR=10.0.5.0/24 ...
# level=info msg="Subnet filtering applied successfully" filterCount=3 totalSubnets=3
```

**修复版本说明**:
- **Helm Chart**: 在 OCI 部分添加了 `subnet-ids-filter` 配置
- **Operator 代码**: 在 `Resync()` 函数中应用 `IPAMSubnetsIDs` 过滤
- **镜像版本**: `operator-oci:oci-1213-fix` 或更高版本

**验证测试结果 (2025年12月13日验证)**:

在3节点K8s集群 (us-ashburn-1 区域) 上成功验证了此修复:

| 配置项 | 值 |
|--------|-----|
| 白名单子网 | sub5 (10.0.5.0/24), sub6 (10.0.6.0/24), sub7 (10.0.7.0/24) |
| Operator镜像 | `operator-oci:oci-1213-fix` |
| 测试Pod数量 | 100个 |

**测试结果**:
```
# VNIC分布 (修复后)
ash-cilium-w1: 10.0.5.3 (primary), 10.0.6.112 (secondary) 
ash-cilium-w2: 10.0.5.4 (primary), 10.0.6.198 (secondary) 
vnic1:         10.0.5.2 (primary), 10.0.6.133 (secondary) 

# Pod IP分布
62 个 Pod 在 10.0.6.x (sub6) ✅
38 个 Pod 在 10.0.5.x (sub5) ✅
0 个 Pod 在非白名单子网 ✅
```

> **注意**: 如果有旧的VNIC在非白名单子网中，需要通过OCI Console 手动删除，Cilium 不会自动清理已存在的 VNIC。删除后，Cilium 会自动在正确的子网中创建新的 VNIC。

---

## 故障排查

### 诊断流程图

```
Pod无法获取IP
     │
     ├─ 检查Pod Events
     │   └─ kubectl describe pod <pod-name>
     │
     ├─ 检查CiliumNode状态
     │   └─ kubectl get ciliumnode <node> -o yaml
     │       │
     │       ├─ VNIC数量 = 0？
     │       │   └─ IAM权限问题 → 检查Dynamic Group + Policy
     │       │
     │       ├─ 所有VNIC的available-ips = 0？
     │       │   └─ IP耗尽 → 扩展Subnet或添加新VNIC
     │       │
     │       └─ VNIC状态异常？
     │           └─ OCI API问题 → 检查Operator日志
     │
     └─ 检查Operator日志
         └─ kubectl logs -n kube-system deployment/cilium-operator
             │
             ├─ "Unauthorized" / "Forbidden"
             │   └─ IAM权限问题
             │
             ├─ "subnet-tags-filter=''"
             │   └─ Subnet Tags配置错误
             │
             └─ "Unable to assign additional IPs"
                 └─ Subnet IP耗尽
```

### 常用诊断命令

```bash
# 1. 快速健康检查
cilium status

# 2. 检查所有Cilium Pods
kubectl get pods -n kube-system -l k8s-app=cilium -o wide

# 3. 检查CiliumNode状态
kubectl get ciliumnode

# 4. 查看特定节点的VNIC详情
kubectl get ciliumnode <node> -o jsonpath='{.status.oci.vnics}' | jq

# 5. 查看Operator日志（最近100行）
kubectl logs -n kube-system deployment/cilium-operator --tail=100

# 6. 查看Agent日志（特定节点）
kubectl logs -n kube-system daemonset/cilium -c cilium-agent --tail=100 -l kubernetes.io/hostname=<node>

# 7. 检查IAM权限
oci iam region list --auth instance_principal

# 8. 检查Subnet Tags
oci network subnet get --subnet-id <subnet-ocid> --query 'data."freeform-tags"' --auth instance_principal
```

### 日志分析关键字

| 问题类型 | 搜索关键字 | 说明 |
|---------|-----------|------|
| **IAM权限** | `Unauthorized`, `Forbidden`, `401`, `403` | 权限不足 |
| **VNIC创建** | `Unable to assign additional IPs`, `create new interface` | VNIC创建 |
| **IP分配** | `IP allocation`, `IPAM`, `no more IPs` | IP分配问题 |
| **Subnet Tags** | `subnet-tags-filter`, `matching subnet` | Subnet Tags |
| **OCI API错误** | `OCI error`, `API error`, `500` | OCI API问题 |

### 获取支持

**收集诊断信息**:

```bash
# 创建诊断目录
mkdir cilium-debug-$(date +%Y%m%d-%H%M%S)
cd cilium-debug-*

# 收集Cilium状态
cilium status > cilium-status.txt

# 收集CiliumNode
kubectl get ciliumnode -o yaml > ciliumnodes.yaml

# 收集Operator日志
kubectl logs -n kube-system deployment/cilium-operator --tail=1000 > operator.log

# 收集Agent日志
for node in $(kubectl get nodes -o jsonpath='{.items[*].metadata.name}'); do
  kubectl logs -n kube-system daemonset/cilium -c cilium-agent -l kubernetes.io/hostname=$node --tail=500 > agent-$node.log
done

# 收集Pod信息
kubectl get pods -A -o wide > all-pods.txt

# 收集Events
kubectl get events -A --sort-by='.lastTimestamp' > events.txt

# 打包
cd ..
tar czf cilium-debug-$(date +%Y%m%d-%H%M%S).tar.gz cilium-debug-*
```

**联系支持**:
- 邮箱: Oracle SEHUB
- 附带上面收集的诊断包

---

## 生产环境最佳实践

### 1. Subnet规划

  **使用/24或更大的Subnet**  
  **为每个AD创建一个Subnet（高可用）**  
  **使用Subnet Tags管理（自动化）**  
  **避免使用/28小Subnet**

### 2. VNIC管理

```yaml
oci:
  vnicPreAllocationThreshold: 0.8  # 80%使用率时预创建
  maxIPsPerVNIC: 32                 # 根据实例形状调整
```

### 3. KubeProxyReplacement 配置（关键！）

```yaml
# 强烈推荐：启用 strict 模式
kubeProxyReplacement: strict
k8sServiceHost: "<Master-Node-IP>"
k8sServicePort: "6443"

# 优势:
#   解决 Pod 访问 NodePort 问题
#   性能提升 4-6 倍（40+ Gbps 吞吐）
#   可删除 kube-proxy（节省资源）
#   配置简单，维护容易
```

**模式对比**:

| 模式 | OCI 环境 | 性能 | 配置难度 | 推荐 |
|------|---------|------|---------|------|
| strict |   完美 | ⭐⭐⭐⭐⭐ | 简单 |   强烈推荐 |
| probe |   良好 | ⭐⭐⭐⭐ | 简单 |   备选 |
| partial |   复杂 | ⭐⭐⭐ | 复杂 |   不推荐 |
| disabled |   有问题 | ⭐⭐ | 简单 |   避免 |


### 4. 监控和告警

```yaml
prometheus:
  enabled: true
  serviceMonitor:
    enabled: true

# 关键指标告警
# - cilium_oci_subnet_ips_used / cilium_oci_subnet_ips_total > 0.85
# - cilium_oci_vnic_creation_errors_total > 0
# - cilium_ipam_allocation_duration_seconds > 5
```

### 4. 高可用配置

```yaml
operator:
  replicas: 2  # 至少2个副本
  
  affinity:
    podAntiAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        - topologyKey: kubernetes.io/hostname
```

### 5. 资源配额

```yaml
# 根据集群规模调整
operator:
  resources:
    requests:
      cpu: 500m
      memory: 512Mi
    limits:
      cpu: 1000m
      memory: 1Gi

agent:
  resources:
    requests:
      cpu: 250m
      memory: 256Mi
    limits:
      cpu: 500m
      memory: 512Mi
```

### 6. 定期维护

- **每周**: 检查Subnet IP使用率
- **每月**: 审核VNIC数量和分布
- **每季度**: 更新Cilium版本（如有新版本）

---

## 快速参考卡片

### 部署命令速查

```bash
# 1. 克隆代码并编译镜像
git clone https://github.com/iafboy/oci_cilium.git && cd oci_cilium
make DOCKER_REGISTRY=<registry> DOCKER_DEV_ACCOUNT=<account> DOCKER_IMAGE_TAG=<tag> docker-cilium-image
make DOCKER_REGISTRY=<registry> DOCKER_DEV_ACCOUNT=<account> DOCKER_IMAGE_TAG=<tag> docker-operator-oci-image

# 2. 准备values文件（修改镜像和VCN OCID等）
cat > ~/cilium-oci-values.yaml <<EOF
...
EOF

# 3. 安装Cilium（使用本地Chart）
helm install cilium ./install/kubernetes/cilium \
  --namespace kube-system \
  -f ~/cilium-oci-values.yaml

# 4. 验证
kubectl wait --for=condition=ready pod -l k8s-app=cilium -n kube-system --timeout=300s
kubectl get pods -n kube-system -l k8s-app=cilium

# 5. 创建测试Pod
kubectl create deployment test-nginx --image=nginx --replicas=3
kubectl get pods -o wide
```
### 提示k8s cluster init 失败 
 
Loaded: masked (Reason: Unit kubelet.service is masked.)
kubelet isn't running or healthy

sudo systemctl unmask kubelet
sudo systemctl daemon-reload
sudo systemctl enable --now kubelet
systemctl status kubelet
sudo kubeadm reset -f
sudo rm -rf /etc/kubernetes/pki
sudo rm -rf /etc/kubernetes/manifests
## woker节点和控制节点都需要清理
**


### 故障排查速查

```bash
# Cilium状态
cilium status

# CiliumNode
kubectl get ciliumnode

# VNIC详情
kubectl get ciliumnode <node> -o jsonpath='{.status.oci.vnics}' | jq

# Operator日志
kubectl logs -n kube-system deployment/cilium-operator --tail=100

# Agent日志
kubectl logs -n kube-system daemonset/cilium -c cilium-agent --tail=100

# IAM测试
oci iam region list --auth instance_principal

# Subnet Tags
oci network subnet get --subnet-id <subnet-ocid> --query 'data."freeform-tags"' --auth instance_principal
```

### Helm操作速查

```bash
# 查看当前配置
helm get values cilium -n kube-system

# 升级配置（需先cd到代码目录）
cd /path/to/oci_cilium
helm upgrade cilium ./install/kubernetes/cilium -n kube-system --reuse-values --set key=value

# 回滚
helm rollback cilium -n kube-system

# 历史版本
helm history cilium -n kube-system
```

---

## 附录

### A. Subnet CIDR参考

| CIDR | 总IP | 可用IP | 适用场景 |
|------|------|--------|----------|
| /28 | 16 | 13 |   不推荐（太小） |
| /27 | 32 | 29 |   开发环境 |
| /26 | 64 | 61 |   小型集群 |
| /25 | 128 | 125 |   测试环境 |
| /24 | 256 | 251 |   生产环境（推荐） |
| /23 | 512 | 509 |   中型集群 |
| /22 | 1024 | 1021 |   大型集群 |
| /20 | 4096 | 4091 |   超大型集群 |

### B. 实例形状VNIC限制
实际可参考OCI官方文档

| 实例形状 | 最大VNIC | 每VNIC最大IP |
|---------|---------|-------------|
| VM.Standard.E5.Flex | 2-8 | 32 |
| VM.Standard3.Flex | 2-8 | 32 |
| BM.Standard.E5.192 | 24 | 32 |
| VM.DenseIO.E5.Flex | 8 | 32 |

---

**祝你部署顺利！** 🎉

如有问题，请参考故障排查章节或联系技术支持。

---

**文档版本**: 2.0  
**创建时间**: 2025年10月27日  
**最后更新**: 2025年12月14日 (添加跨子网通信排查指南、Skip Source/Dest Check 配置)  
**维护者**: Oracle SEHUB 

---

## 高级主题与FAQ

本章节将深入探讨一些高级配置和常见技术问题，帮助你更好地理解和优化Cilium在OCI上的部署。

### 1. Subnet选择策略：`subnet-ids` vs `subnet-tags`

Cilium支持两种模式来发现和选择用于Pod网络的子网：精确的`subnet-ids`和灵活的`subnet-tags`。

**优先级**: `subnet-ids` > `subnet-tags` > `自动发现`

| 配置情况 | 行为 | 说明 |
| :--- | :--- | :--- |
| **只配置 `subnet-ids`** |   **精确控制**：只从指定的Subnet ID列表中选择。 |
| **只配置 `subnet-tags`** |   **灵活管理**：只从带有匹配Tag的Subnet中选择。 |
| **同时配置两者** |   **`subnet-ids`优先**：`subnet-tags`配置将被忽略。 |
| **都不配置** |   **自动发现**：从VCN下所有Subnet中选择，不推荐生产使用。 |

**给客户的建议**:
*   **固定架构**: 如果你的Pod子网是固定的，推荐使用`subnet-ids`，配置直观且精确。
*   **动态架构**: 如果你未来可能增加新的Pod子网，推荐使用`subnet-tags`，扩展时只需为新子网打上Tag即可，无需修改Cilium配置。

**代码实现**:
当前代码实现**不支持**同时使用ID和Tag进行“与”逻辑过滤。请根据你的运维模式选择其中一种。

### 2. 预分配 (`preAllocate`) 深度解析

#### Q: `preAllocate` 能否设置为0？
**A**: **技术上可以，但生产环境强烈不推荐！** 这会关闭Cilium IPAM的核心优势——“IP地址缓冲池”，导致每个Pod启动时都需实时向OCI申请IP，性能急剧下降。

**性能对比 (创建100个Pod)**:

| `preAllocate` 值 | 平均每Pod启动时间 | API调用次数 | 性能评价 |
| :--- | :--- | :--- | :--- |
| **0** | **~4.2秒** | ~100次 |   **极差**，有API限流风险(测试过程中触发了）) |
| **8** | **~1.8秒** | ~13次 |   **良好**，推荐 |
| **16** | **~1.2秒** | ~7次 |   **优秀**，适合高密度节点 |

#### Q: 预分配的原理和流程是什么？
**A**: Cilium的预分配机制是一个主动的、基于水位线的缓冲池管理系统。

**核心公式**:
`需要分配的IP数 = 预设水位线 (preAllocate) - 当前空闲IP数`

**详细流程**:
1.  **监控 (每10秒)**：Cilium Operator定期检查每个节点上已使用和可用的IP地址数量。
2.  **计算需求**：当`当前空闲IP数`低于`preAllocate`水位线时，计算出需要补充的IP数量。
3.  **触发分配**：向OCI API发起请求，在节点上已有的VNIC上分配新的IP地址。
4.  **创建新VNIC**：如果所有现有VNIC都已满，则会自动创建一个新的VNIC并分配IP。
5.  **Pod使用**：当新Pod创建时，Cilium Agent直接从本地内存中的“可用地址池”快速取出一个IP，耗时**小于100毫秒**。

### 3. 安全组(NSG)与VNIC的关联

#### Q: 一个安全组(NSG)能否关联多个VNIC？
**A**: **完全可以，并且这是OCI的推荐实践**。一个NSG可以关联到任意数量的VNIC，没有上限，这使得统一管理安全策略非常高效。

#### Q: 如何在Cilium中实现？
**A**: Cilium本身不直接管理NSG。最佳实践是**在Subnet级别配置默认NSG**。

**实现步骤**:
1.  **创建专用NSG**：为Pod网络创建一个专用的NSG（例如`cilium-pod-nsg`），并配置好Pod互通、出入网等规则。
2.  **更新Subnet**：在创建或更新Pod所使用的Subnet时，将其**默认NSG**设置为你创建的`cilium-pod-nsg`。
3.  **自动关联**：当Cilium在该Subnet中创建任何新的VNIC时，OCI会自动将该Subnet的默认NSG关联到新创建的VNIC上。

**配置示例 (OCI CLI)**:
```bash
# 1. 创建一个NSG
NSG_ID=$(oci network nsg create --vcn-id <vcn-id> --display-name "cilium-pod-nsg" --query 'data.id' --raw-output)

# 2. 为NSG添加入站规则 (例如，允许同NSG内所有流量)
oci network nsg rules add --nsg-id $NSG_ID --direction INGRESS --protocol all --source-type NETWORK_SECURITY_GROUP --source $NSG_ID

# 3. 更新Subnet，将其默认NSG指向我们创建的NSG
oci network subnet update --subnet-id <pod-subnet-id> --nsg-ids "[\"$NSG_ID\"]"
```
通过这种方式，你可以实现对所有Cilium管理的VNIC进行统一、高效的安全策略管理。

### 4. 性能优化建议

#### 4.1 根据节点Pod密度调整preAllocate

```bash
# 如果你的节点将运行大量Pod(60+)，建议提高preAllocate值
# 需先cd到OCI Cilium代码目录
cd /path/to/oci_cilium
helm upgrade cilium ./install/kubernetes/cilium \
  --namespace kube-system \
  --reuse-values \
  --set ipam.preAllocate=16
```

#### 4.2 配置Prometheus监控(如果已有Prometheus)

```bash
# 确认Prometheus ServiceMonitor已创建
kubectl get servicemonitor -n kube-system -l app.kubernetes.io/name=cilium

# 在Prometheus中添加告警规则
cat > ~/cilium-alerts.yaml <<'EOF'
groups:
  - name: cilium-oci-ipam
    rules:
      - alert: CiliumOCISubnetIPsHighUsage
        expr: (cilium_oci_subnet_ips_used / cilium_oci_subnet_ips_total) > 0.85
        for: 10m
        annotations:
          summary: "Subnet IP使用率超过85%"
      
      - alert: CiliumOCIVNICCreationFailed
        expr: increase(cilium_oci_vnic_creation_errors_total[5m]) > 0
        annotations:
          summary: "VNIC创建失败"
EOF
```

### 到这里cilium for OCI部署完成！

你已成功在新节点上完成了Cilium OCI IPAM的部署。如果遇到任何问题，请参考[故障排查](#故障排查)章节。

**下一步**:
- 部署你的应用到Kubernetes集群
- 配置Cilium Network Policy进行微隔离
- 设置持续监控和告警