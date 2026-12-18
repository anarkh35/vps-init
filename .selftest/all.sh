#!/usr/bin/env bash
# 自检总入口（七层）：
#   0) vps-init.sh --self-test  内置自检 —— 语法 / 取值白名单 / JSON 转义与结构（只读，不联网）
#   1) run.sh      桩沙箱冒烟 —— 跑通全 9 个模块，捕获未定义变量与流程中断
#   2) verify.sh   定向验证   —— 状态优先级 / 防火墙规则 / 私网过滤 / apt 索引刷新 / 下载约定
#   3) unit.sh     单元测试   —— 直接 source 真实脚本（编码 / 链接 / 校验 / JSON 构造器 / 下载封装 / 状态转义）
#   4) renders.sh  渲染回归   —— 走真实 CLI 入口，对输出做 JSON 校验与字段断言
#   5) crlf.sh     CRLF 回归   —— 自愈块结构等价证明 + 检测/净化/exec 机制端到端
#   6) fuzz.sh     边界模糊   —— 只读命令取值矩阵：坏参数不崩、退出码合理、--json 可解析
#
# 用法： bash .selftest/all.sh
# 前置： 无。不触碰真实系统路径；沙箱改在系统临时目录的独立副本里跑，不在仓库内落产物。
set -uo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
cd "$REPO" || exit 1

# 各层会在 .selftest/ 下反复生成/删除沙箱（etc/root/bin/state/log…）。直接在仓库里跑时
# 仓库常位于 OneDrive：同步/杀软会锁文件，Windows 回收站包装器也可能删除失败（trash-failed），
# 造成随机假红并让 OneDrive 反复同步生成-删除记录。这里把被测文件复制到系统临时目录的
# 独立副本中执行，结束时清理 —— 仓库里不再产生沙箱产物。
WORK="$(mktemp -d "/tmp/vps-init-selftest.XXXXXX")" || { echo "创建临时目录失败，终止"; exit 1; }
_cleanup() { cd "$REPO" 2>/dev/null || cd /; command rm -rf -- "$WORK" >/dev/null 2>&1 || true; }
trap _cleanup EXIT
mkdir -p "$WORK/.selftest" "$WORK/web" "$WORK/.githooks"
cp vps-init.sh overview.md README.md "$WORK/" || exit 1
cp .selftest/*.sh "$WORK/.selftest/" || exit 1
[[ -f web/index.html ]] && { cp web/index.html "$WORK/web/" || exit 1; }
[[ -f .githooks/pre-commit ]] && { cp .githooks/pre-commit "$WORK/.githooks/" || true; }
cd "$WORK" || exit 1
# 标记「已在临时副本内」：各层脚本据此不再二次转移，直接在本 WORK 里跑
export VPS_INIT_SELFTEST_WORK=1

rc=0
SKIPPED=()
stage() { # stage <显示名> <命令...>
    # 退出码 0 只代表"没崩"；层内断言是否真的执行过，看输出里的 RESULT: SKIP 标记
    # （缺 python 时 renders/crlf 两层会整层跳过，必须与"通过"区分开，否则就是假绿）
    local name="$1"; shift
    echo
    echo "################ ${name} ################"
    local log; log="$(mktemp "/tmp/.vps-init.allstage.XXXXXX")"
    if "$@" | tee "$log"; then
        if grep -q '^RESULT: SKIP' "$log"; then
            echo "---- ${name} 跳过（缺依赖，断言未执行，不计入通过）----"
            SKIPPED+=("$name")
        else
            echo "---- ${name} 通过 ----"
        fi
        command rm -f "$log"
    else
        # 失败时保留完整日志：输出可能被终端截断，日志是唯一无截断的现场
        echo "---- ${name} 失败（完整日志保留：${log}）----"; rc=1
    fi
}

echo "==> 语法检查"
bash -n vps-init.sh || { echo "语法错误，终止"; exit 1; }
echo "    OK"

stage "内置自检（vps-init.sh --self-test）" bash vps-init.sh --self-test
for s in run:冒烟 verify:定向 unit:单元 renders:渲染 crlf:CRLF回归 fuzz:边界模糊; do
    f="${s%%:*}"; name="${s##*:}"
    stage "${name}测试（.selftest/${f}.sh）" bash ".selftest/${f}.sh"
done

echo
if [[ $rc -ne 0 ]]; then
    echo "======== 存在失败项，请查看上方输出 ========"
elif [[ ${#SKIPPED[@]} -gt 0 ]]; then
    echo "======== 自检通过，但有 ${#SKIPPED[@]} 层跳过（断言未执行）：${SKIPPED[*]} ========"
else
    echo "======== 七层自检全部通过 ========"
fi
exit $rc
