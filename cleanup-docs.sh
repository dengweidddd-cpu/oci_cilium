#!/bin/bash
# =====================================================
# Cilium OCI IPAM 文档清理脚本
# =====================================================
# 
# 功能：
#   1. 创建归档目录结构
#   2. 移动历史文档到归档目录
#   3. 删除重复/过时文档
#   4. 保留核心文档
#
# 使用方法：
#   1. 先执行 dry-run 模式查看将要执行的操作
#      ./cleanup-docs.sh --dry-run
#   2. 确认无误后执行实际清理
#      ./cleanup-docs.sh
#
# 日期: 2025-11-11
# =====================================================

set -e

BASE_DIR="/home/ubuntu/xiaomi-cilium/cilium-official-fork-1022"
DRY_RUN=false

# 解析参数
if [[ "$1" == "--dry-run" ]]; then
    DRY_RUN=true
    echo "🔍 DRY-RUN 模式：仅显示将要执行的操作，不实际修改文件"
    echo ""
fi

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# =====================================================
# 辅助函数
# =====================================================

execute_cmd() {
    local cmd="$1"
    local desc="$2"
    
    if [ "$DRY_RUN" = true ]; then
        echo -e "${YELLOW}[DRY-RUN]${NC} $desc"
        echo "  → $cmd"
    else
        echo -e "${GREEN}[EXEC]${NC} $desc"
        eval "$cmd"
    fi
}

delete_file() {
    local file="$1"
    if [ -f "$file" ]; then
        execute_cmd "rm '$file'" "删除: $(basename $file)"
    fi
}

move_file() {
    local src="$1"
    local dest_dir="$2"
    if [ -f "$src" ]; then
        execute_cmd "mv '$src' '$dest_dir/'" "移动: $(basename $src) → $dest_dir/"
    fi
}

create_dir() {
    local dir="$1"
    if [ ! -d "$dir" ]; then
        execute_cmd "mkdir -p '$dir'" "创建目录: $dir"
    fi
}

# =====================================================
# 步骤 1: 创建归档目录结构
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📂 步骤 1: 创建归档目录结构"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

create_dir "$BASE_DIR/Dengwei/archive"
create_dir "$BASE_DIR/Dengwei/archive/test-reports"
create_dir "$BASE_DIR/Dengwei/archive/development"
create_dir "$BASE_DIR/Dengwei/archive/code-review"
create_dir "$BASE_DIR/Dengwei/archive/routing-debug"
create_dir "$BASE_DIR/Dengwei/archive/vnic-tests"
create_dir "$BASE_DIR/Dengwei/archive/old-docs"
create_dir "$BASE_DIR/Dengwei/scripts"

echo ""

# =====================================================
# 步骤 2: 根目录 - 删除路由调试文档
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🗑️ 步骤 2: 清理根目录 - 路由调试文档"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

delete_file "$BASE_DIR/OCI-ROUTING-CORRECT-SOLUTION.md"
delete_file "$BASE_DIR/OCI-SUBNET-ROUTING-FINAL-ANALYSIS.md"
delete_file "$BASE_DIR/ROUTING-CONFIG-ANALYSIS.md"
move_file "$BASE_DIR/ROUTING-ROOT-CAUSE-ANALYSIS.md" "$BASE_DIR/Dengwei/archive/routing-debug"
delete_file "$BASE_DIR/URGENT-FIX-OCI-ROUTING.md"

echo ""

# =====================================================
# 步骤 3: 根目录 - 移动 VNIC 测试报告到归档
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 3: 归档 VNIC 测试报告"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/TEST-REPORT-VNIC-LIMITS-v1.md" "$BASE_DIR/Dengwei/archive/vnic-tests"
move_file "$BASE_DIR/TEST-REPORT-VNIC-LIMITS-v2-EXTENDED.md" "$BASE_DIR/Dengwei/archive/vnic-tests"
move_file "$BASE_DIR/VNIC-AUTO-CREATION-SUCCESS-REPORT.md" "$BASE_DIR/Dengwei/archive/vnic-tests"
move_file "$BASE_DIR/subnet-tags-auto-vnic-SUCCESS-REPORT.md" "$BASE_DIR/Dengwei/archive/vnic-tests"
delete_file "$BASE_DIR/W2-NO-VNIC-CREATION-ANALYSIS.md"
move_file "$BASE_DIR/OCI-VNIC-IP-LIMITS-GUIDE.md" "$BASE_DIR/Dengwei/archive/vnic-tests"

echo ""

# =====================================================
# 步骤 4: 根目录 - 删除重复的部署指南
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🗑️ 步骤 4: 删除重复的部署指南"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

delete_file "$BASE_DIR/OCI-DEPLOYMENT-AND-DEBUG-GUIDE.md"
delete_file "$BASE_DIR/QUICK-DEPLOYMENT-CHECKLIST.md"

echo ""

# =====================================================
# 步骤 5: 根目录 - 删除旧版验证报告
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🗑️ 步骤 5: 删除旧版验证报告"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

delete_file "$BASE_DIR/FIX-VERIFICATION-REPORT.md"

echo ""

# =====================================================
# 步骤 6: 根目录 - 移动调试脚本
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 6: 移动调试脚本到 Dengwei/scripts/"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/clean-and-retest.sh" "$BASE_DIR/Dengwei/scripts"
move_file "$BASE_DIR/create-and-monitor.sh" "$BASE_DIR/Dengwei/scripts"
move_file "$BASE_DIR/debug-and-deploy.sh" "$BASE_DIR/Dengwei/scripts"
move_file "$BASE_DIR/diagnose-instance-not-found.sh" "$BASE_DIR/Dengwei/scripts"
delete_file "$BASE_DIR/fix-oci-routing.sh"
move_file "$BASE_DIR/monitor-and-test.sh" "$BASE_DIR/Dengwei/scripts"
move_file "$BASE_DIR/step-by-step-vnic-test.sh" "$BASE_DIR/Dengwei/scripts"
move_file "$BASE_DIR/test-subnet-tags-auto-vnic.sh" "$BASE_DIR/Dengwei/scripts"
delete_file "$BASE_DIR/test-w2-vnic-debug.sh"

echo ""

# =====================================================
# 步骤 7: 根目录 - 移动调试指南
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 7: 归档调试指南"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/debug-operator-guide.md" "$BASE_DIR/Dengwei/archive/old-docs"
move_file "$BASE_DIR/fix-instance-not-found.md" "$BASE_DIR/Dengwei/archive/old-docs"
move_file "$BASE_DIR/fix-oci-security-lists-guide.md" "$BASE_DIR/Dengwei/archive/old-docs"

echo ""

# =====================================================
# 步骤 8: 根目录 - 移动测试 YAML
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 8: 移动测试 YAML 文件"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/auto-vnic-test-pods.yaml" "$BASE_DIR/Dengwei/archive/vnic-tests"
move_file "$BASE_DIR/auto-vnic-test-w2-pods.yaml" "$BASE_DIR/Dengwei/archive/vnic-tests"
move_file "$BASE_DIR/cilium-oci-vnic-limits-test.yaml" "$BASE_DIR/Dengwei/archive/vnic-tests"
move_file "$BASE_DIR/ciliumnode-crd-modified.yaml" "$BASE_DIR/Dengwei/archive/old-docs"
move_file "$BASE_DIR/oci-crd-addition.yaml" "$BASE_DIR/Dengwei/archive/old-docs"
delete_file "$BASE_DIR/oci-routing-fix-daemonset.yaml"

echo ""

# =====================================================
# 步骤 9: 根目录 - 处理旧版配置文件
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🗑️ 步骤 9: 删除旧版配置文件"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

delete_file "$BASE_DIR/cilium-oci-production.yaml"

echo ""

# =====================================================
# 步骤 10: Dengwei/ - 删除重复的部署手册
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🗑️ 步骤 10: Dengwei/ - 删除重复文档"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

delete_file "$BASE_DIR/Dengwei/CILIUM_OCI_IPAM_DEPLOYMENT_MANUAL.md"
delete_file "$BASE_DIR/Dengwei/CILIUM_OCI_IPAM_COMMAND_REFERENCE.md"

echo ""

# =====================================================
# 步骤 11: Dengwei/ - 归档测试报告
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 11: Dengwei/ - 归档测试报告"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/Dengwei/NETWORK_CONNECTIVITY_FULL_TEST_REPORT.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/NETWORK_CONNECTIVITY_TEST_REPORT.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/NETWORK_CONNECTIVITY_TEST_REPORT_OLD.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_FINAL_TEST_REPORT.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_FINAL_VALIDATION_REPORT.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_FIRST_TEST_STATUS.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_TEST_EXECUTION_REPORT.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_TEST_RESULTS.md" "$BASE_DIR/Dengwei/archive/test-reports"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_TESTING_SESSION1_REPORT.md" "$BASE_DIR/Dengwei/archive/test-reports"

echo ""

# =====================================================
# 步骤 12: Dengwei/ - 归档开发文档
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 12: Dengwei/ - 归档开发文档"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/Dengwei/BUILD_IN_PROGRESS.md" "$BASE_DIR/Dengwei/archive/development"
move_file "$BASE_DIR/Dengwei/DEPLOYMENT_PLAN_V115_BASED_ON_V113.md" "$BASE_DIR/Dengwei/archive/development"
move_file "$BASE_DIR/Dengwei/DEPLOYMENT_STATUS_IMAGE_PULL_BLOCKED.md" "$BASE_DIR/Dengwei/archive/development"
move_file "$BASE_DIR/Dengwei/AUTO_VNIC_CREATION_FIX.md" "$BASE_DIR/Dengwei/archive/development"
move_file "$BASE_DIR/Dengwei/AGENT_DEPLOYMENT_TROUBLESHOOTING.md" "$BASE_DIR/Dengwei/archive/development"
move_file "$BASE_DIR/Dengwei/SUBNET_SELECTION_ANALYSIS_REPORT.md" "$BASE_DIR/Dengwei/archive/development"

echo ""

# =====================================================
# 步骤 13: Dengwei/ - 归档代码审计报告
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 13: Dengwei/ - 归档代码审计报告"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/Dengwei/OCI_IPAM_CODE_AUDIT_REPORT_CN.md" "$BASE_DIR/Dengwei/archive/code-review"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_CODE_CLEANUP_METADATA.md" "$BASE_DIR/Dengwei/archive/code-review"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_CODE_FIX_REPORT_CN.md" "$BASE_DIR/Dengwei/archive/code-review"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_CODE_REVIEW_CRITICAL_ANALYSIS.md" "$BASE_DIR/Dengwei/archive/code-review"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_DEEP_CODE_COMPARISON_BUGS.md" "$BASE_DIR/Dengwei/archive/code-review"
move_file "$BASE_DIR/Dengwei/OCI_IPAM_FIXES_SUMMARY.md" "$BASE_DIR/Dengwei/archive/code-review"

echo ""

# =====================================================
# 步骤 14: Dengwei/ - 删除旧版快速参考
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🗑️ 步骤 14: Dengwei/ - 删除旧版快速参考"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

delete_file "$BASE_DIR/Dengwei/OCI_IPAM_QUICK_START.md"
delete_file "$BASE_DIR/Dengwei/OCI_QUICK_REFERENCE.md"
delete_file "$BASE_DIR/Dengwei/TEST_QUICK_REFERENCE.md"
delete_file "$BASE_DIR/Dengwei/NETWORK_TEST_QUICK_REFERENCE.md"
delete_file "$BASE_DIR/Dengwei/OCI_IPAM_TESTING_QUICK_REF.md"

echo ""

# =====================================================
# 步骤 15: Dengwei/ - 移动脚本
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 15: Dengwei/ - 整理脚本文件"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# Dengwei 目录下的脚本已经在正确位置，只需移动其中部分
move_file "$BASE_DIR/Dengwei/monitor-build.sh" "$BASE_DIR/Dengwei/scripts"
move_file "$BASE_DIR/Dengwei/setup-ssh-trust.sh" "$BASE_DIR/Dengwei/scripts"

echo ""

# =====================================================
# 步骤 16: Documentation/oci/ - 归档迁移文档
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📦 步骤 16: Documentation/oci/ - 归档迁移文档"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

move_file "$BASE_DIR/Documentation/oci/OCI_IPAM_MIGRATION_COMPLETE_SUMMARY.md" "$BASE_DIR/Dengwei/archive/old-docs"

echo ""

# =====================================================
# 完成
# =====================================================

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "✅ 清理完成！"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

if [ "$DRY_RUN" = true ]; then
    echo "这是 DRY-RUN 模式的输出。"
    echo "如果确认无误，请执行: $0"
    echo ""
else
    echo "文档清理已完成！"
    echo ""
    echo "归档文件位置:"
    echo "  - 测试报告: Dengwei/archive/test-reports/"
    echo "  - 开发文档: Dengwei/archive/development/"
    echo "  - 代码审计: Dengwei/archive/code-review/"
    echo "  - 路由调试: Dengwei/archive/routing-debug/"
    echo "  - VNIC测试: Dengwei/archive/vnic-tests/"
    echo "  - 旧文档:   Dengwei/archive/old-docs/"
    echo "  - 脚本文件: Dengwei/scripts/"
    echo ""
    echo "核心文档保留在:"
    echo "  - Documentation/oci/ (生产文档)"
    echo "  - Dengwei/ (开发文档和最新变更)"
    echo "  - 根目录: CILIUM_CONFIG_FILES_README.md, deploy-cilium-oci.sh 等"
    echo ""
fi
