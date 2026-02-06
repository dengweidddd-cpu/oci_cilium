#!/bin/bash
# Cilium Subnet IDs 功能测试脚本
# 版本: cilium-oci-1210

set -e

echo "================================================"
echo "Cilium OCI IPAM - Subnet IDs 功能测试"
echo "版本: cilium-oci-1210"
echo "日期: $(date '+%Y-%m-%d %H:%M:%S')"
echo "================================================"
echo ""

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# VCN OCID
VCN_OCID="ocid1.vcn.oc1.ap-singapore-2.amaaaaaaak7gbriaqakycgfd5ot4lqbbotqsqb6erjznqrqma633t5zvr3mq"

echo -e "${BLUE}步骤1: 获取Subnet OCID${NC}"
echo "正在查询VCN中的所有subnet..."
echo ""

# 获取所有subnet
SUBNETS_JSON=$(oci network subnet list \
  --vcn-id "$VCN_OCID" \
  --all \
  --auth instance_principal 2>&1)

if [ $? -ne 0 ]; then
    echo -e "${RED}错误: 无法查询subnet列表${NC}"
    echo "$SUBNETS_JSON"
    echo ""
    echo -e "${YELLOW}请手动从OCI Console获取以下subnet的OCID：${NC}"
    echo "  - sub5-pub (10.0.5.0/24)"
    echo "  - sub6-pub (10.0.6.0/24)"
    echo "  - sub7-pub (10.0.7.0/24)"
    echo ""
    echo "然后编辑文件: cilium-oci-values-subnetids-test.yaml"
    echo "替换 REPLACE_WITH_SUBx_OCID 为实际的OCID"
    exit 1
fi

# 提取pub subnet
echo "$SUBNETS_JSON" | jq -r '.data[] | select(.["display-name"] | contains("pub")) | "[\(.["display-name"])] \(.id) - \(.["cidr-block"])"' 2>/dev/null || {
    echo -e "${YELLOW}无法解析subnet信息，请手动获取${NC}"
}

echo ""
echo -e "${YELLOW}================================================${NC}"
echo -e "${YELLOW}请按以下步骤操作：${NC}"
echo -e "${YELLOW}================================================${NC}"
echo ""
echo "1. 从上面的输出或OCI Console中获取这3个subnet的OCID："
echo "   - sub5-pub (10.0.5.0/24)"
echo "   - sub6-pub (10.0.6.0/24)"
echo "   - sub7-pub (10.0.7.0/24)"
echo ""
echo "2. 编辑配置文件："
echo "   vi cilium-oci-values-subnetids-test.yaml"
echo ""
echo "3. 替换以下占位符为实际OCID："
echo "   REPLACE_WITH_SUB5_OCID"
echo "   REPLACE_WITH_SUB6_OCID"
echo "   REPLACE_WITH_SUB7_OCID"
echo ""
echo "4. 确认配置后，运行以下命令部署："
echo ""
echo -e "${GREEN}   helm upgrade cilium cilium/cilium \\${NC}"
echo -e "${GREEN}     --version 1.15.2 \\${NC}"
echo -e "${GREEN}     --namespace kube-system \\${NC}"
echo -e "${GREEN}     --values cilium-oci-values-subnetids-test.yaml${NC}"
echo ""
echo "5. 监控部署进度："
echo "   kubectl rollout status daemonset/cilium -n kube-system"
echo "   kubectl rollout status deployment/cilium-operator -n kube-system"
echo ""
echo "6. 验证功能："
echo "   kubectl logs -n kube-system deployment/cilium-operator | grep -i subnet"
echo ""
echo -e "${BLUE}================================================${NC}"
echo ""

# 检查是否可以直接提取OCID
echo -e "${BLUE}尝试自动提取Subnet OCID...${NC}"
echo ""

SUB5_OCID=$(echo "$SUBNETS_JSON" | jq -r '.data[] | select(.["display-name"] == "sub5-pub") | .id' 2>/dev/null)
SUB6_OCID=$(echo "$SUBNETS_JSON" | jq -r '.data[] | select(.["display-name"] == "sub6-pub") | .id' 2>/dev/null)
SUB7_OCID=$(echo "$SUBNETS_JSON" | jq -r '.data[] | select(.["display-name"] == "sub7-pub") | .id' 2>/dev/null)

if [ -n "$SUB5_OCID" ] && [ -n "$SUB6_OCID" ] && [ -n "$SUB7_OCID" ]; then
    echo -e "${GREEN}✓ 成功提取到Subnet OCID！${NC}"
    echo ""
    echo "sub5-pub: $SUB5_OCID"
    echo "sub6-pub: $SUB6_OCID"
    echo "sub7-pub: $SUB7_OCID"
    echo ""
    
    # 自动更新配置文件
    echo -e "${BLUE}正在自动更新配置文件...${NC}"
    cp cilium-oci-values-subnetids-test.yaml cilium-oci-values-subnetids-test.yaml.bak
    
    sed -i "s|REPLACE_WITH_SUB5_OCID|$SUB5_OCID|g" cilium-oci-values-subnetids-test.yaml
    sed -i "s|REPLACE_WITH_SUB6_OCID|$SUB6_OCID|g" cilium-oci-values-subnetids-test.yaml
    sed -i "s|REPLACE_WITH_SUB7_OCID|$SUB7_OCID|g" cilium-oci-values-subnetids-test.yaml
    
    echo -e "${GREEN}✓ 配置文件已更新！${NC}"
    echo ""
    echo -e "${YELLOW}请检查配置文件是否正确：${NC}"
    echo "cat cilium-oci-values-subnetids-test.yaml | grep -A 3 subnetIDs"
    echo ""
    
    # 显示subnetIDs配置
    echo -e "${BLUE}当前subnetIDs配置：${NC}"
    grep -A 5 "subnetIDs:" cilium-oci-values-subnetids-test.yaml
    echo ""
    
    echo -e "${GREEN}================================================${NC}"
    echo -e "${GREEN}配置文件已准备就绪！${NC}"
    echo -e "${GREEN}================================================${NC}"
    echo ""
    echo -e "${YELLOW}是否继续部署？(y/n)${NC}"
    read -p "> " CONTINUE
    
    if [ "$CONTINUE" = "y" ] || [ "$CONTINUE" = "Y" ]; then
        echo ""
        echo -e "${BLUE}开始部署 Cilium cilium-oci-1210...${NC}"
        echo ""
        
        # 备份当前Helm values
        echo "备份当前配置..."
        helm get values cilium -n kube-system > /tmp/cilium-values-before-subnetids-test-$(date +%Y%m%d-%H%M%S).yaml
        
        # 部署
        echo "执行Helm upgrade..."
        helm upgrade cilium cilium/cilium \
          --version 1.15.2 \
          --namespace kube-system \
          --values cilium-oci-values-subnetids-test.yaml
        
        echo ""
        echo -e "${GREEN}✓ Helm upgrade 已提交${NC}"
        echo ""
        echo "等待Pod更新..."
        sleep 5
        
        # 监控部署
        echo ""
        echo -e "${BLUE}监控Cilium Agent部署进度...${NC}"
        kubectl rollout status daemonset/cilium -n kube-system --timeout=300s
        
        echo ""
        echo -e "${BLUE}监控Cilium Operator部署进度...${NC}"
        kubectl rollout status deployment/cilium-operator -n kube-system --timeout=300s
        
        echo ""
        echo -e "${GREEN}================================================${NC}"
        echo -e "${GREEN}部署完成！${NC}"
        echo -e "${GREEN}================================================${NC}"
        echo ""
        
        # 验证
        echo -e "${BLUE}开始验证...${NC}"
        echo ""
        
        echo "1. 检查Pod状态:"
        kubectl get pods -n kube-system -l k8s-app=cilium
        echo ""
        
        echo "2. 检查Operator日志（查找subnet-ids相关信息）:"
        kubectl logs -n kube-system deployment/cilium-operator --tail=50 | grep -i subnet || echo "未找到subnet相关日志"
        echo ""
        
        echo "3. 检查CiliumNode状态:"
        kubectl get ciliumnode
        echo ""
        
        echo -e "${YELLOW}详细验证步骤：${NC}"
        echo ""
        echo "查看Operator完整日志:"
        echo "  kubectl logs -n kube-system deployment/cilium-operator -f"
        echo ""
        echo "查看Agent日志:"
        echo "  kubectl logs -n kube-system ds/cilium -f"
        echo ""
        echo "创建测试Pod验证IP分配:"
        echo "  kubectl run test-subnet-ids --image=nginx --replicas=3"
        echo "  kubectl get pods -o wide"
        echo ""
        echo "检查Pod IP是否在新subnet范围内 (10.0.5.0/24, 10.0.6.0/24, 10.0.7.0/24)"
        echo ""
        
    else
        echo ""
        echo -e "${YELLOW}部署已取消${NC}"
        echo "配置文件已准备好: cilium-oci-values-subnetids-test.yaml"
        echo "备份文件: cilium-oci-values-subnetids-test.yaml.bak"
        echo ""
    fi
    
else
    echo -e "${YELLOW}无法自动提取Subnet OCID${NC}"
    echo "请手动完成上述步骤"
    echo ""
fi
