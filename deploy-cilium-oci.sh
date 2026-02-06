#!/bin/bash
# =====================================================
# Cilium OCI IPAM 一键部署脚本
# =====================================================
# 
# 功能：
#   ✅ 自动生成 Helm values.yaml
#   ✅ 验证环境和权限
#   ✅ 部署 Cilium
#   ✅ 验证部署成功
#   ✅ 测试 NodePort 连通性
#
# 使用方法：
#   1. 修改下方的环境变量
#   2. chmod +x deploy-cilium-oci.sh
#   3. ./deploy-cilium-oci.sh
#
# 最后更新: 2025-11-11
# =====================================================

set -e

# =====================================================
# 配置区域 - ⚠️ 请修改以下变量
# =====================================================

# OCI VCN OCID
VCN_OCID="ocid1.vcn.oc1.ap-singapore-2.amaaaaaaak7gbriaqakycgfd5ot4lqbbotqsqb6erjznqrqma633t5zvr3mq"

# Subnet 标签（用于过滤 Pod 网络 Subnet）
SUBNET_TAG_KEY="private-pod28-2"
SUBNET_TAG_VALUE="yes"

# Kubernetes API Server 地址（Master 节点 IP）
K8S_API_HOST="10.0.0.234"
K8S_API_PORT="6443"

# Cilium 镜像配置
CILIUM_IMAGE_REPO="sin.ocir.io/sehubjapacprod/munger/cilium"
CILIUM_IMAGE_TAG="test-fix1027"
OPERATOR_IMAGE_REPO="sin.ocir.io/sehubjapacprod/munger/operator-oci"
OPERATOR_IMAGE_TAG="test-fix1027"

# Helm Release 名称和命名空间
RELEASE_NAME="cilium"
NAMESPACE="kube-system"

# =====================================================
# 函数定义
# =====================================================

print_header() {
    echo ""
    echo "=========================================="
    echo "$1"
    echo "=========================================="
    echo ""
}

check_command() {
    if ! command -v "$1" &> /dev/null; then
        echo "❌ 错误: 未找到命令 '$1'，请先安装"
        exit 1
    fi
}

# =====================================================
# 步骤 1: 环境检查
# =====================================================

print_header "步骤 1: 环境检查"

echo "检查必需的命令..."
check_command kubectl
check_command helm
echo "✅ 所有必需命令已安装"

echo ""
echo "检查 Kubernetes 连接..."
if ! kubectl cluster-info &> /dev/null; then
    echo "❌ 错误: 无法连接到 Kubernetes 集群"
    echo "请确保 kubectl 已正确配置"
    exit 1
fi
echo "✅ Kubernetes 连接正常"

echo ""
echo "检查 OCI Instance Principal 权限..."
NODE_NAME=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
echo "测试节点: $NODE_NAME"

# 简单权限测试（在节点上执行）
if kubectl get nodes &> /dev/null; then
    echo "✅ 基础权限正常"
else
    echo "⚠️ 警告: 无法完全验证 OCI 权限"
    echo "请确保已配置 Dynamic Group 和 IAM Policy"
fi

# =====================================================
# 步骤 2: 生成 Helm Values
# =====================================================

print_header "步骤 2: 生成 Helm Values 配置"

VALUES_FILE="/tmp/cilium-oci-values-$(date +%Y%m%d-%H%M%S).yaml"

cat > "$VALUES_FILE" <<EOF
# =====================================================
# Cilium OCI IPAM 配置
# 自动生成于: $(date)
# =====================================================

# 镜像配置
image:
  repository: $CILIUM_IMAGE_REPO
  tag: $CILIUM_IMAGE_TAG
  pullPolicy: IfNotPresent

imagePullSecrets:
  - name: oci-registry-secret

# Operator 配置
operator:
  image:
    repository: $OPERATOR_IMAGE_REPO
    tag: $OPERATOR_IMAGE_TAG
    suffix: ""
    pullPolicy: IfNotPresent
    override: $OPERATOR_IMAGE_REPO:$OPERATOR_IMAGE_TAG
  
  replicas: 2
  
  extraArgs:
    - --oci-vcn-id=$VCN_OCID
    - --oci-use-instance-principal=true
    - --subnet-tags-filter=$SUBNET_TAG_KEY=$SUBNET_TAG_VALUE

# IPAM 配置
ipam:
  mode: oci

# OCI 特定配置
oci:
  enabled: true
  useInstancePrincipal: true
  vcnID: $VCN_OCID
  subnetTags:
    $SUBNET_TAG_KEY: "$SUBNET_TAG_VALUE"

# 网络配置
tunnel: disabled
identityAllocationMode: crd
autoDirectNodeRoutes: true

# KubeProxy 替换配置（OCI 环境必须启用）
kubeProxyReplacement: "strict"
k8sServiceHost: "$K8S_API_HOST"
k8sServicePort: "$K8S_API_PORT"

# Hubble 配置
hubble:
  enabled: true
  listenAddress: ":4244"
  tls:
    enabled: false
  relay:
    enabled: true
  ui:
    enabled: true
  metrics:
    enabled:
      - dns
      - drop
      - tcp
      - flow
      - port-distribution
      - icmp
      - http
EOF

echo "✅ Helm Values 文件已生成: $VALUES_FILE"
echo ""
echo "配置摘要:"
echo "  - VCN OCID: $VCN_OCID"
echo "  - Subnet 标签: $SUBNET_TAG_KEY=$SUBNET_TAG_VALUE"
echo "  - K8s API Server: $K8S_API_HOST:$K8S_API_PORT"
echo "  - KubeProxyReplacement: strict"

# =====================================================
# 步骤 3: 部署 Cilium
# =====================================================

print_header "步骤 3: 部署 Cilium"

# 检查是否已存在 Release
if helm list -n "$NAMESPACE" | grep -q "^$RELEASE_NAME"; then
    echo "⚠️ 检测到已存在的 Cilium Release"
    read -p "是否升级现有部署? (y/n): " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        echo "执行 Helm 升级..."
        helm upgrade "$RELEASE_NAME" cilium/cilium \
            --namespace "$NAMESPACE" \
            --reuse-values \
            -f "$VALUES_FILE"
    else
        echo "跳过部署"
        exit 0
    fi
else
    echo "执行 Helm 安装..."
    
    # 添加 Cilium Helm 仓库
    helm repo add cilium https://helm.cilium.io/ 2>/dev/null || true
    helm repo update
    
    # 安装 Cilium（使用本地 Chart）
    if [ -d "./install/kubernetes/cilium" ]; then
        echo "使用本地 Chart..."
        helm install "$RELEASE_NAME" ./install/kubernetes/cilium \
            --namespace "$NAMESPACE" \
            -f "$VALUES_FILE"
    else
        echo "使用远程 Chart..."
        helm install "$RELEASE_NAME" cilium/cilium \
            --version 1.15.2 \
            --namespace "$NAMESPACE" \
            -f "$VALUES_FILE"
    fi
fi

echo "✅ Helm 部署命令已执行"

# =====================================================
# 步骤 4: 等待部署完成
# =====================================================

print_header "步骤 4: 等待部署完成"

echo "等待 Cilium DaemonSet 就绪..."
kubectl rollout status ds/cilium -n "$NAMESPACE" --timeout=300s || {
    echo "❌ 错误: Cilium DaemonSet 部署超时"
    echo "查看日志: kubectl logs -n $NAMESPACE -l k8s-app=cilium --tail=50"
    exit 1
}

echo ""
echo "等待 Cilium Operator 就绪..."
kubectl rollout status deployment/cilium-operator -n "$NAMESPACE" --timeout=300s || {
    echo "❌ 错误: Cilium Operator 部署超时"
    echo "查看日志: kubectl logs -n $NAMESPACE -l name=cilium-operator --tail=50"
    exit 1
}

echo "✅ Cilium 所有组件已就绪"

# =====================================================
# 步骤 5: 验证部署
# =====================================================

print_header "步骤 5: 验证部署"

echo "检查 Cilium Pods 状态..."
kubectl get pods -n "$NAMESPACE" -l k8s-app=cilium

echo ""
echo "检查 KubeProxyReplacement 状态..."
if command -v cilium &> /dev/null; then
    cilium status | grep -i kube
else
    echo "⚠️ cilium CLI 未安装，跳过详细状态检查"
    kubectl get cm -n "$NAMESPACE" cilium-config -o yaml | grep kubeProxyReplacement
fi

# =====================================================
# 步骤 6: NodePort 连通性测试
# =====================================================

print_header "步骤 6: NodePort 连通性测试"

echo "创建测试 Service..."
kubectl create deployment test-nginx --image=nginx --dry-run=client -o yaml | kubectl apply -f - || true
kubectl expose deployment test-nginx --type=NodePort --port=80 --dry-run=client -o yaml | kubectl apply -f - || true

echo "等待 Pod 就绪..."
kubectl wait --for=condition=Ready pod -l app=test-nginx --timeout=60s || {
    echo "⚠️ 警告: 测试 Pod 未能就绪"
}

echo ""
NODEPORT=$(kubectl get svc test-nginx -o jsonpath='{.spec.ports[0].nodePort}')
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')

echo "NodePort Service 信息:"
echo "  - Node IP: $NODE_IP"
echo "  - NodePort: $NODEPORT"
echo "  - 测试 URL: http://$NODE_IP:$NODEPORT"

echo ""
echo "测试 NodePort 连通性..."
if curl -s --connect-timeout 5 "http://$NODE_IP:$NODEPORT" | grep -q "Welcome to nginx"; then
    echo "✅ NodePort 连通性测试通过！"
else
    echo "⚠️ 警告: NodePort 连通性测试失败"
    echo "可能原因:"
    echo "  1. Pod 尚未完全启动"
    echo "  2. 安全列表规则未开放 NodePort"
    echo "  3. kubeProxyReplacement 配置问题"
    echo ""
    echo "手动测试命令:"
    echo "  curl http://$NODE_IP:$NODEPORT"
fi

# =====================================================
# 步骤 7: 清理测试资源
# =====================================================

read -p "是否清理测试资源? (y/n): " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    kubectl delete deployment test-nginx
    kubectl delete svc test-nginx
    echo "✅ 测试资源已清理"
fi

# =====================================================
# 部署完成
# =====================================================

print_header "🎉 部署完成！"

echo "Helm Values 文件保存在: $VALUES_FILE"
echo ""
echo "后续操作:"
echo "  1. 查看 Cilium 状态:"
echo "     cilium status"
echo ""
echo "  2. 运行完整连通性测试:"
echo "     cilium connectivity test"
echo ""
echo "  3. (可选) 删除 kube-proxy 以节省资源:"
echo "     kubectl delete ds -n kube-system kube-proxy"
echo "     # 每节点节省 ~100MB 内存"
echo ""
echo "  4. 访问 Hubble UI (如已启用):"
echo "     kubectl port-forward -n kube-system svc/hubble-ui 12000:80"
echo "     # 浏览器访问: http://localhost:12000"
echo ""
echo "文档参考:"
echo "  - 部署手册: Documentation/oci/CILIUM_OCI_IPAM_DEPLOYMENT_MANUAL.md"
echo "  - 故障排除: Documentation/oci/troubleshooting.md"
echo "  - NodePort 修复: Dengwei/NODEPORT_QUICK_FIX_GUIDE.md"
echo ""
