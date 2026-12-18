#!/usr/bin/env bash
# 边界模糊回归（第 7 层）：只读命令的取值矩阵
#   价值：这些路径不进 run.sh 的全模块沙箱，unit/renders 也只覆盖「正常值」；
#   坏参数一旦触发 unbound variable / 语法错 / 未定义函数，用户看到的就是一行行号。
#   本层对每个用例要求：进程正常结束（0/1）、无 bash 内部错误、--json 输出可解析。
#
# 用法： bash .selftest/fuzz.sh
# 前置： 仅 bash；JSON 校验需要 python/python3，缺省时跳过该子项（输出 RESULT: SKIP，
#        整层仍执行崩溃检查，不会假绿）。
set -uo pipefail

# 单层直接执行时自动转到系统临时目录副本（见 relocate.sh）；all.sh 内已复制过，不再重复
source "$(dirname "${BASH_SOURCE[0]}")/relocate.sh"
selftest_relocate_if_needed "$0" "$@"
SELF="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$SELF/../vps-init.sh"
cd "$SELF/.." || exit 1

pass=0 fail=0
CRASH_RE='unbound variable|syntax error|command not found|Traceback|bad array subscript|integer expression expected|unexpected EOF'
ok()   { pass=$((pass+1)); printf 'PASS  %s\n' "$1"; }
bad()  { fail=$((fail+1)); printf 'FAIL  %s\n' "$1"; }

# 期望 rc 的用例：run_rc <描述> <期望rc集合(逗号)> <参数...>
run_rc() {
    local desc="$1" want="$2"; shift 2
    local out rc
    out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?
    if grep -qE "$CRASH_RE" <<<"$out"; then
        bad "$desc（bash 内部错误）"; printf '%s\n' "$out" | tail -3 | sed 's/^/      /'; return
    fi
    if [[ ",${want}," == *",${rc},"* ]]; then ok "$desc（rc=$rc）"; else bad "$desc（rc=$rc，期望 ${want}）"; fi
}
# 只要不崩溃、rc 为 0/1 即可（探测型用例）
run_any() {
    local desc="$1"; shift
    local out rc
    out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?
    if grep -qE "$CRASH_RE" <<<"$out"; then
        bad "$desc（bash 内部错误）"; printf '%s\n' "$out" | tail -3 | sed 's/^/      /'; return
    fi
    if [[ $rc -le 1 ]]; then ok "$desc（rc=$rc）"; else bad "$desc（rc=$rc，超出 0/1）"; fi
}
# JSON 输出必须可解析：run_json <描述> <参数...>
PY=""
command -v python3 >/dev/null 2>&1 && PY=python3
[[ -z $PY ]] && command -v python >/dev/null 2>&1 && PY=python
run_json() {
    local desc="$1"; shift
    local out rc
    out="$(bash "$SCRIPT" "$@" 2>/dev/null)"; rc=$?
    if grep -qE "$CRASH_RE" <<<"$out"; then bad "$desc（bash 内部错误）"; return; fi
    if [[ -z $PY ]]; then
        printf 'RESULT: SKIP  %s（缺 python，未校验 JSON）\n' "$desc"; return
    fi
    if printf '%s' "$out" | "$PY" -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
        ok "$desc（JSON 可解析）"
    else
        bad "$desc（JSON 不可解析）"
    fi
}

echo "===== A. --print-config 取值边界 ====="
run_any "空 --ips 占位"                  --print-config
run_any "单 v4"                          --print-config --ips 1.2.3.4
run_any "v4+v6 混合"                     --print-config --ips 1.2.3.4,2001:db8::1
run_any "ips 含空格"                     --print-config --ips "1.2.3.4, 5.6.7.8"
run_any "非法 ips"                       --print-config --ips not-an-ip
run_any "超长节点名(300)"                --print-config --ips 1.2.3.4 --node-name "$(printf 'N%.0s' {1..300})"
run_any "特殊字符节点名"                 --print-config --ips 1.2.3.4 --node-name 'a"b\c$d`e'
run_any "中文节点名"                     --print-config --ips 1.2.3.4 --node-name 东京-测试
run_rc  "hop-range 反向被拒"  1          --print-config --ips 1.2.3.4 --hop-range 50000:30000
run_rc  "hop-range 非数字被拒" 1         --print-config --ips 1.2.3.4 --hop-range abc
run_rc  "hop-interval 非法被拒" 1        --print-config --ips 1.2.3.4 --hop-interval 5x
run_rc  "带宽三段被拒" 1                 --print-config --ips 1.2.3.4 --sb-bandwidth 1:2:3
run_rc  "up-mbps 0 被拒" 1               --print-config --ips 1.2.3.4 --up-mbps 0
run_rc  "uuid 非法被拒" 1                --print-config --ips 1.2.3.4 --uuid zzz
run_rc  "域名非法被拒" 1                 --print-config --ips 1.2.3.4 --domain 'bad_domain!'
run_rc  "client-domain 非法被拒" 1       --print-config --ips 1.2.3.4 --client-domain '-bad-'
run_rc  "reality-dest 带端口被拒" 1      --print-config --ips 1.2.3.4 --reality-dest a.com:443
run_any "reality-dest 裸 IPv6 放行"      --print-config --ips 1.2.3.4 --reality-dest 2001:db8::1
run_rc  "cert-cn 通配被拒" 1             --print-config --ips 1.2.3.4 --cert-cn '*.a.com'
run_rc  "nat-map 非法被拒" 1             --print-config --ips 1.2.3.4 --nat-map xx=1
run_rc  "nat-ports 越界被拒" 1           --print-config --ips 1.2.3.4 --nat-ports 70000
run_rc  "ssh-port 越界被拒" 1            --print-config --ips 1.2.3.4 --ssh-port 0
run_any "vless/hy2 同端口放行"           --print-config --ips 1.2.3.4 --vless-port 443 --hy2-port 443

echo "===== B. --print-outbounds 边界 ====="
run_any "outbounds 单 v6"                --print-outbounds --ips 2001:db8::1
run_any "outbounds 多 IP"                --print-outbounds --ips 1.1.1.1,2.2.2.2,2001:db8::1,2001:db8::2
run_any "outbounds 分族域名"             --print-outbounds --ips 1.2.3.4 --client-domain-v4 v4.example.com --client-domain-v6 v6.example.com
run_any "outbounds 关闭跳跃"             --print-outbounds --ips 1.2.3.4 --no-hop

echo "===== C. --status / --doctor 机器可读输出 ====="
run_json "status --json"                 --status --json
run_json "doctor --json"                 --doctor --json
run_json "status --json + NAT"           --status --json --nat --nat-ports 30443 --nat-map vless=30443

echo "===== D. 参数冲突与非法组合 ====="
run_rc  "keep+new 冲突被拒" 1            --print-outbounds --keep-config --new-config
run_rc  "rotate+keep 冲突被拒" 1         --print-outbounds --rotate-secrets --keep-config
run_rc  "裸 -- 不崩溃" 0,1               --
run_rc  "未知参数被拒" 1                 --no-such-flag

echo
echo "================================================"
printf '通过 %d 项，失败 %d 项\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
