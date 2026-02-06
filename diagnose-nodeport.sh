#!/bin/bash
# Cilium NodePort 连接性测试和诊断脚本
# 用途: 快速诊断 NodePort 问题并提供修复建议

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

echo -e "${BLUE}========================================${NC}"
echo -e "${BLUE}Cilium NodePort 连接性诊断工具${NC}"
echo -e "${BLUE}========================================${NC}"
echo ""

# 检查函数
check_status() {
    if [ $? -eq 0 ]; then
        echo -e "${GREEN}✅ $1${NC}"
        return 0
    else
        echo -e "${RED}❌ $1${NC}"
        return 1
    fi
}

warn() {
    echo -e "${YELLOW}⚠️  $1${NC}"
}

info() {
    echo -e "${BLUE}ℹ️  $1${NC}"
}

# 1. 检查 Cilium 状态
echo -e "\n${BLUE}[1/8] 检查 Cilium 运行状态${NC}"
kubectl get pods -n kube-system -l k8s-app=cilium --no-headers > /dev/null 2>&1
check_status "Cilium Pods 运行中"

CILIUM_PODS=$(kubectl get pods -n kube-system -l k8s-app=cilium --no-headers | wc -l)
info "发现 ${CILIUM_PODS} 个 Cilium Pod"

# 2. 检查 KubeProxyReplacement 配置
echo -e "\n${BLUE}[2/8] 检查 KubeProxyReplacement 配置${NC}"
KPR_STATUS=$(kubectl exec -n kube-system ds/cilium -- cilium status 2>/dev/null | grep "KubeProxyReplacement" | awk '{print $2}')

if [[ "$KPR_STATUS" == "Strict" ]]; then
    check_status "KubeProxyReplacement: Strict (最佳配置)"
    KPR_ENABLED=1
elif [[ "$KPR_STATUS" == "Partial" ]] || [[ "$KPR_STATUS" == "Probe" ]]; then
    warn "KubeProxyReplacement: $KPR_STATUS (部分启用)"
    KPR_ENABLED=0
else
    check_status "KubeProxyReplacement: Disabled (存在 NodePort 问题)"
    KPR_ENABLED=0
fi

# 3. 检查 Tunnel 模式
echo -e "\n${BLUE}[3/8] 检查网络模式${NC}"
TUNNEL_MODE=$(kubectl get cm -n kube-system cilium-config -o jsonpath='{.data.tunnel}')
ROUTING_MODE=$(kubectl get cm -n kube-system cilium-config -o jsonpath='{.data.routing-mode}')

echo "  Tunnel: $TUNNEL_MODE"
echo "  Routing: $ROUTING_MODE"

if [[ "$TUNNEL_MODE" == "disabled" ]] && [[ "$KPR_ENABLED" -eq 0 ]]; then
    warn "Native routing + KPR disabled 会导致 NodePort 问题"
fi

# 4. 检查 kube-proxy
echo -e "\n${BLUE}[4/8] 检查 kube-proxy 状态${NC}"
if kubectl get ds -n kube-system kube-proxy > /dev/null 2>&1; then
    KUBE_PROXY_PODS=$(kubectl get pods -n kube-system -l k8s-app=kube-proxy --no-headers | wc -l)
    info "kube-proxy 运行中 (${KUBE_PROXY_PODS} Pods)"
    
    if [[ "$KPR_STATUS" == "Strict" ]]; then
        warn "KPR Strict 模式下 kube-proxy 是冗余的，可以删除"
    fi
else
    info "kube-proxy 未安装"
fi

# 5. 创建测试服务
echo -e "\n${BLUE}[5/8] 创建测试服务${NC}"
kubectl create deployment test-nginx --image=nginx --dry-run=client -o yaml | kubectl apply -f - > /dev/null 2>&1
kubectl expose deployment test-nginx --type=NodePort --port=80 --dry-run=client -o yaml | kubectl apply -f - > /dev/null 2>&1

# 等待 Pod 就绪
echo "  等待 Pod 就绪..."
kubectl wait --for=condition=ready pod -l app=test-nginx --timeout=60s > /dev/null 2>&1
check_status "测试服务创建成功"

# 获取服务信息
NODE_PORT=$(kubectl get svc test-nginx -o jsonpath='{.spec.ports[0].nodePort}')
CLUSTER_IP=$(kubectl get svc test-nginx -o jsonpath='{.spec.clusterIP}')
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[0].address}')

info "NodePort: ${NODE_IP}:${NODE_PORT}"
info "ClusterIP: ${CLUSTER_IP}:80"

# 6. 测试从 Master 节点访问 NodePort
echo -e "\n${BLUE}[6/8] 测试从 Master 节点访问 NodePort${NC}"
if timeout 5 curl -s http://${NODE_IP}:${NODE_PORT} > /dev/null 2>&1; then
    check_status "Master → NodePort 连接成功"
    MASTER_TO_NODEPORT=1
else
    check_status "Master → NodePort 连接失败"
    MASTER_TO_NODEPORT=0
fi

# 7. 创建测试 Pod 并测试
echo -e "\n${BLUE}[7/8] 测试从 Pod 访问 NodePort${NC}"

# 创建测试 Pod
kubectl run test-client --image=curlimages/curl --restart=Never --command -- sleep 3600 > /dev/null 2>&1 || true
kubectl wait --for=condition=ready pod/test-client --timeout=60s > /dev/null 2>&1

# 测试 ClusterIP
echo "  测试 Pod → ClusterIP..."
if kubectl exec test-client -- curl -s --connect-timeout 5 http://${CLUSTER_IP}:80 > /dev/null 2>&1; then
    check_status "Pod → ClusterIP 连接成功"
    POD_TO_CLUSTERIP=1
else
    check_status "Pod → ClusterIP 连接失败"
    POD_TO_CLUSTERIP=0
fi

# 测试 NodePort
echo "  测试 Pod → NodePort..."
if kubectl exec test-client -- curl -s --connect-timeout 5 http://${NODE_IP}:${NODE_PORT} > /dev/null 2>&1; then
    check_status "Pod → NodePort 连接成功"
    POD_TO_NODEPORT=1
else
    check_status "Pod → NodePort 连接失败"
    POD_TO_NODEPORT=0
fi

# 8. 生成诊断报告
echo -e "\n${BLUE}[8/8] 生成诊断报告${NC}"
echo ""
echo -e "${BLUE}========================================${NC}"
echo -e "${BLUE}诊断结果总结${NC}"
echo -e "${BLUE}========================================${NC}"
echo ""

# 配置信息
echo -e "${BLUE}配置信息:${NC}"
echo "  KubeProxyReplacement: $KPR_STATUS"
echo "  Tunnel 模式: $TUNNEL_MODE"
echo "  Routing 模式: $ROUTING_MODE"
echo "  kube-proxy: $(kubectl get ds -n kube-system kube-proxy > /dev/null 2>&1 && echo '已安装' || echo '未安装')"
echo ""

# 测试结果
echo -e "${BLUE}连接测试结果:${NC}"
[[ $MASTER_TO_NODEPORT -eq 1 ]] && echo -e "  ${GREEN}✅${NC} Master → NodePort" || echo -e "  ${RED}❌${NC} Master → NodePort"
[[ $POD_TO_CLUSTERIP -eq 1 ]] && echo -e "  ${GREEN}✅${NC} Pod → ClusterIP" || echo -e "  ${RED}❌${NC} Pod → ClusterIP"
[[ $POD_TO_NODEPORT -eq 1 ]] && echo -e "  ${GREEN}✅${NC} Pod → NodePort" || echo -e "  ${RED}❌${NC} Pod → NodePort"
echo ""

# 问题分析和建议
echo -e "${BLUE}问题分析:${NC}"

if [[ $POD_TO_NODEPORT -eq 1 ]]; then
    echo -e "  ${GREEN}✅ 所有测试通过！NodePort 工作正常。${NC}"
elif [[ $POD_TO_CLUSTERIP -eq 1 ]] && [[ $POD_TO_NODEPORT -eq 0 ]]; then
    echo -e "  ${RED}❌ 检测到 NodePort 问题${NC}"
    echo ""
    echo "  根本原因:"
    echo "    - Cilium 使用 native routing 模式 (tunnel: disabled)"
    echo "    - KubeProxyReplacement 被禁用 (kubeProxyReplacement: $KPR_STATUS)"
    echo "    - Pod 流量不经过宿主机 iptables，导致 NodePort DNAT 失效"
    echo ""
    echo -e "  ${YELLOW}推荐解决方案:${NC}"
    echo "    启用 Cilium KubeProxyReplacement (推荐)"
    echo ""
    echo "    执行以下命令："
    echo "    1. 编辑 cilium-oci-values.yaml，添加："
    echo "       kubeProxyReplacement: \"strict\""
    echo "       k8sServiceHost: \"$NODE_IP\""
    echo "       k8sServicePort: \"6443\""
    echo ""
    echo "    2. 升级 Cilium:"
    echo "       helm upgrade cilium ./install/kubernetes/cilium \\"
    echo "         --namespace kube-system \\"
    echo "         -f cilium-oci-values.yaml"
    echo ""
    echo "    3. 等待重启:"
    echo "       kubectl rollout status daemonset/cilium -n kube-system"
    echo ""
    echo -e "  详细文档: ${BLUE}./Dengwei/NODEPORT_QUICK_FIX_GUIDE.md${NC}"
else
    echo -e "  ${RED}❌ 检测到严重网络问题${NC}"
    echo "    - ClusterIP 和 NodePort 都不工作"
    echo "    - 建议检查 Cilium 日志："
    echo "      kubectl logs -n kube-system ds/cilium --tail=100"
fi

# 清理测试资源
echo ""
echo -e "${BLUE}清理测试资源${NC}"
kubectl delete pod test-client --ignore-not-found=true > /dev/null 2>&1
kubectl delete svc test-nginx --ignore-not-found=true > /dev/null 2>&1
kubectl delete deployment test-nginx --ignore-not-found=true > /dev/null 2>&1
info "测试资源已清理"

echo ""
echo -e "${BLUE}========================================${NC}"
echo -e "${BLUE}诊断完成${NC}"
echo -e "${BLUE}========================================${NC}"

# 返回状态码
if [[ $POD_TO_NODEPORT -eq 1 ]]; then
    exit 0
else
    exit 1
fi
