#!/usr/bin/env bash
# 单元测试台：直接 source 真实脚本（vps-init.sh 末尾有"只被直接执行才跑 main"的守卫），
# 不再用 `head -n -1` 剪出来的 lib.sh 副本 —— 副本一旦漂移，测的就不是要发布的那个文件。

# 单层直接执行时自动转到系统临时目录副本（见 relocate.sh）；all.sh 内已复制过，不再重复
source "$(dirname "${BASH_SOURCE[0]}")/relocate.sh"
selftest_relocate_if_needed "$0" "$@"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SELF/../vps-init.sh"
# 被测脚本自带 set -Eeuo pipefail。作为测试台，这里必须关掉 -e：
# 否则一条"期望失败"的调用（fetch_file 重试耗尽、need_port 拒绝非法值…）
# 会直接把整个测试台带崩，后面的用例全部看不到，问题会被掩盖。
# 保留 -u / pipefail，仍然能抓到拼写错误与管道半途失败。
set +e

# Windows/MSYS 的挂载点不支持 POSIX 权限位：chmod 不报错但也不生效。
# 权限类断言在目标平台（Debian）上有意义，在本机无法验证，因此先探测能力再决定是否断言，
# 避免把"平台差异"误报成"功能回归"。
FS_HAS_PERM=0
_pp="$SELF/.perm_probe"; : > "$_pp"
chmod 600 "$_pp" 2>/dev/null || true
[[ "$(stat -c %a "$_pp" 2>/dev/null)" == "600" ]] && FS_HAS_PERM=1
rm -f "$_pp"

pass=0; fail=0
chk() { # chk <描述> <期望> <实际>
    if [[ "$2" == "$3" ]]; then pass=$((pass+1)); printf 'PASS  %s\n' "$1"
    else fail=$((fail+1)); printf 'FAIL  %s\n      期望=[%s]\n      实际=[%s]\n' "$1" "$2" "$3"; fi
}

echo "=========== T1 urlenc 百分号编码 ==========="
chk "base64 含 + / =" 'a%2Bb%2Fc%3Dd' "$(urlenc 'a+b/c=d')"
chk "空格与 # & ? :"      'x%20y%23z%26w%3Fv%3Au' "$(urlenc 'x y#z&w?v:u')"
chk "% 优先不二次编码"     '%25%20%2520' "$(urlenc '% %20')"
chk "字面 %20 编码一次"    '%2520' "$(urlenc '%20')"
chk "at 与引号"           'a%40b%22c' "$(urlenc 'a@b"c')"
chk "IPv6 冒号"           '2001%3Adb8%3A%3A1' "$(urlenc '2001:db8::1')"

echo
echo "=========== T2 分享链接（IPv6 + 特殊节点名） ==========="
NODE_IPS=('2001:db8::1')
T_VL=('东京 #1 v4-vl')
T_HY2=('东京 #1 v4-hy2')
VLESS_PORT=443; HY2_PORT=16407; HOP_RANGE=""
REALITY_SNI="a.example.com"; REALITY_PUB="PUB-KEY_123"; SHORT_ID="0123456789abcdef"
CERT_CN="bing.com"; CERT_HASH=""
UUID="11111111-2222-4333-8444-555555555555"
HY2_PW="p+q/r=s"; OBFS_PW="o+q/r=s"
v="$(vless_link_for 0)"; h="$(hy2_link_for 0)"
echo "  vless : $v"
echo "  hy2   : $h"
chk "vless 主机加方括号" '1' "$([[ $v == *"@[2001:db8::1]:443?"* ]] && echo 1 || echo 0)"
chk "vless 节点名已编码（含非 ASCII UTF-8 字节）" '1' "$([[ $v == *'#%E4%B8%9C%E4%BA%AC%20%231%20v4-vl'* ]] && echo 1 || echo 0)"
chk "hy2 密码已编码"     '1' "$([[ $h == *'hysteria2://p%2Bq%2Fr%3Ds@[2001:db8::1]:16407/'* ]] && echo 1 || echo 0)"
chk "hy2 无指纹走 insecure" '1' "$([[ $h == *'&insecure=1'* ]] && echo 1 || echo 0)"
CERT_SHA256="252a35f2ee445063319242ea044c931559d60bdac7f8fd2e5669112b01a7c9dd"
CERT_HASH="ab+cd/ef="
h2="$(hy2_link_for 0)"
chk "hy2 有指纹走 pinSHA256（证书指纹 hex，非公钥哈希）" '1' \
    "$([[ $h2 == *"&pinSHA256=${CERT_SHA256}"* ]] && echo 1 || echo 0)"
chk "hy2 链接不含公钥哈希 base64" '0' \
    "$([[ $h2 == *'ab%2Bcd'* ]] && echo 1 || echo 0)"
chk "hy2 缺证书指纹时降级 insecure" '1' \
    "$( CERT_SHA256=''; l="$(hy2_link_for 0)"; \
        [[ $l == *'&insecure=1'* && $l != *'pinSHA256'* ]] && echo 1 || echo 0 )"
CERT_SHA256=""

echo
echo "=========== T3 端口跳跃 mport 与单端口 ==========="
HOP_RANGE="30000:50000"
h3="$(hy2_link_for 0)"
chk "mport 冒号转连字符" '1' "$([[ $h3 == *'&mport=30000-50000'* ]] && echo 1 || echo 0)"
chk "authority 携带官方跳跃段（16407,30000-50000）" '1' \
    "$([[ $h3 == *'@'*':16407,30000-50000/'* ]] && echo 1 || echo 0)"
chk "单端口链接 authority 不含逗号跳跃段" '1' \
    "$( HOP_RANGE=''; l="$(hy2_link_for 0)"; \
        [[ $l == *':16407/'* && $l != *':16407,'* ]] && echo 1 || echo 0 )"

echo
echo "=========== T4 is_private_addr 边界 ==========="
chk "10.0.0.1 私网"       'private' "$(is_private_addr 10.0.0.1 && echo private || echo public)"
chk "100.63.0.1 公网"     'public'  "$(is_private_addr 100.63.0.1 && echo private || echo public)"
chk "100.64.0.1 CGNAT"    'private' "$(is_private_addr 100.64.0.1 && echo private || echo public)"
chk "100.127.255.1 CGNAT" 'private' "$(is_private_addr 100.127.255.1 && echo private || echo public)"
chk "100.108.0.1 CGNAT"   'private' "$(is_private_addr 100.108.0.1 && echo private || echo public)"
chk "100.109.0.1 CGNAT"   'private' "$(is_private_addr 100.109.0.1 && echo private || echo public)"
chk "100.118.0.1 CGNAT"   'private' "$(is_private_addr 100.118.0.1 && echo private || echo public)"
chk "100.119.0.1 CGNAT"   'private' "$(is_private_addr 100.119.0.1 && echo private || echo public)"
chk "100.128.0.1 公网"    'public'  "$(is_private_addr 100.128.0.1 && echo private || echo public)"
chk "172.15.0.1 公网"     'public'  "$(is_private_addr 172.15.0.1 && echo private || echo public)"
chk "172.16.0.1 私网"     'private' "$(is_private_addr 172.16.0.1 && echo private || echo public)"
chk "172.31.255.1 私网"   'private' "$(is_private_addr 172.31.255.1 && echo private || echo public)"
chk "172.32.0.1 公网"     'public'  "$(is_private_addr 172.32.0.1 && echo private || echo public)"
chk "192.0.2.1 文档段"    'private' "$(is_private_addr 192.0.2.1 && echo private || echo public)"
chk "224.0.0.1 组播"      'private' "$(is_private_addr 224.0.0.1 && echo private || echo public)"
chk "fe80::1 链路本地"    'private' "$(is_private_addr fe80::1 && echo private || echo public)"
chk "febf::1 链路本地"    'private' "$(is_private_addr febf::1 && echo private || echo public)"
chk "fd00::1 ULA"         'private' "$(is_private_addr fd00::1 && echo private || echo public)"
chk "2001:db8::1 文档段"  'private' "$(is_private_addr 2001:db8::1 && echo private || echo public)"
chk "2606:4700::1 公网"   'public'  "$(is_private_addr 2606:4700::1 && echo private || echo public)"
chk "1.2.3.4 公网"        'public'  "$(is_private_addr 1.2.3.4 && echo private || echo public)"

echo
echo "=========== T5 状态文件优先级 ==========="
STATE_DIR="$SELF/state"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
STATE_FILE="$STATE_DIR/state.env"
SSH_PORT=2222; UUID="keep-me"; load_state
chk "首次无状态文件不变" '2222' "$SSH_PORT"
save_state
chk "状态文件已生成" '1' "$([[ -s $STATE_FILE ]] && echo 1 || echo 0)"
if [[ $FS_HAS_PERM -eq 1 ]]; then
    chk "状态文件权限 600" '600' "$(stat -c %a "$STATE_FILE")"
else
    printf 'SKIP  状态文件权限 600（本机文件系统不支持 POSIX 权限位；Debian 上由 save_state 的 chmod 600 保证）\n'
fi
SSH_PORT=51736; UUID=""; load_state          # 无 CLI 指定 → 应回填
chk "回填 SSH_PORT" '2222' "$SSH_PORT"
chk "回填 UUID"     'keep-me' "$UUID"
SSH_PORT=51736; declare -A CLI_SET=([SSH_PORT]=1); load_state
chk "CLI 优先于状态文件" '51736' "$SSH_PORT"
declare -A CLI_SET=()

echo
echo "=========== T6 --ips 解析（方括号 IPv6） ==========="
IP_LIST="1.2.3.4,[2001:db8::1]"; detect_ips
chk "detect_ips 去方括号" '1.2.3.4 2001:db8::1' "${NODE_IPS[*]}"
IP_LIST="1.2.3.4,[2001:db8::1]"; ips_from_args
chk "ips_from_args 去方括号" '1.2.3.4 2001:db8::1' "${NODE_IPS[*]}"

echo
echo "=========== T7 sshd 主配置注释（幂等性） ==========="
cat > "$SELF/sshd_config" <<'EOF'
Include /etc/ssh/sshd_config.d/*.conf
#Port 22
Port 22
PermitRootLogin yes
PasswordAuthentication yes
#PasswordAuthentication yes
EOF
KEYS=(Port PasswordAuthentication PermitRootLogin PubkeyAuthentication \
      KbdInteractiveAuthentication PermitEmptyPasswords ChallengeResponseAuthentication)
for k in "${KEYS[@]}"; do
    sed -i -E "s|^([[:space:]]*${k}[[:space:]].*)$|# \\1  # vps-init|" "$SELF/sshd_config"
done
cp "$SELF/sshd_config" "$SELF/sshd_config.1"
for k in "${KEYS[@]}"; do
    sed -i -E "s|^([[:space:]]*${k}[[:space:]].*)$|# \\1  # vps-init|" "$SELF/sshd_config"
done
sed 's/^/      /' "$SELF/sshd_config"
chk "二次执行不叠加注释" '1' "$(cmp -s "$SELF/sshd_config" "$SELF/sshd_config.1" && echo 1 || echo 0)"

echo
echo "=========== T8 ipt_head 幂等（桩 iptables） ==========="
# 桩目录可能在上次清理后不存在；单独跑 unit.sh（不经 all.sh 的冒烟层）也要能自建
mkdir -p "$SELF/bin"
cat > "$SELF/bin/fakeipt" <<'EOF'
#!/usr/bin/env bash
# 只按"链 + 规则体"记账，忽略动作符（-C/-A/-I）与 -I 的位置参数，
# 这样才能模拟真实 iptables 的：-C 命中则不再重复插入
log="$FAKE_LOG"
op="${1:-}"; shift || true
chain="${1:-}"; shift || true
if [[ "$op" == "-I" ]]; then shift || true; fi
key="$chain $*"
if [[ "$op" == "-C" ]]; then
    grep -qxF "RULE $key" "$log" 2>/dev/null && exit 0 || exit 1
fi
echo "RULE $key" >> "$log"
EOF
chmod +x "$SELF/bin/fakeipt"
: > "$SELF/unit-ipt.log"; FAKE_LOG="$SELF/unit-ipt.log"; export FAKE_LOG
ipt_head "$SELF/bin/fakeipt" INPUT -p tcp --dport 22 -j ACCEPT
ipt_head "$SELF/bin/fakeipt" INPUT -p tcp --dport 22 -j ACCEPT
ipt_head "$SELF/bin/fakeipt" INPUT -i lo -j ACCEPT
ipt_head "$SELF/bin/fakeipt" INPUT -i lo -j ACCEPT
chk "重复调用只落两条规则" '2' "$(wc -l < "$SELF/unit-ipt.log" | tr -d ' ')"

echo
echo "=========== T9 入站监听决策 hy2_listen_addrs ==========="
BIND_MAP=()
NODE_IPS=(1.1.1.1); BIND_ALL=""
hy2_listen_addrs; chk "单 v4 → 单实例 0.0.0.0" '0.0.0.0' "${HY2_LISTEN_ADDRS[*]}"
chk "单 v4 → listen 不含公网 IP" '0' "$( [[ " ${HY2_LISTEN_ADDRS[*]} " == *' 1.1.1.1 '* ]] && echo 1 || echo 0 )"
chk "单 v4 → 拆分标志 0" '0' "$HY2_SPLIT_BY_IP"
NODE_IPS=(2001:db8::1)
hy2_listen_addrs; chk "单 v6 → 单实例 ::" '::' "${HY2_LISTEN_ADDRS[*]}"
chk "单 v6 → 拆分标志 0" '0' "$HY2_SPLIT_BY_IP"
NODE_IPS=(1.1.1.1 2001:db8::1)
hy2_listen_addrs; chk "单 v4+单 v6 → 单实例 ::" '::' "${HY2_LISTEN_ADDRS[*]}"
NODE_IPS=(1.1.1.1 2.2.2.2)
hy2_listen_addrs; chk "多 v4 → 按 IP 拆分" '1.1.1.1 2.2.2.2' "${HY2_LISTEN_ADDRS[*]}"
chk "多 v4 → 拆分标志 1" '1' "$HY2_SPLIT_BY_IP"
NODE_IPS=(2001:db8::1 2001:db8::2)
hy2_listen_addrs; chk "多 v6 → 按 IP 拆分" '2001:db8::1 2001:db8::2' "${HY2_LISTEN_ADDRS[*]}"
NODE_IPS=(1.1.1.1 2.2.2.2)
BIND_ALL=1
hy2_listen_addrs; chk "--bind-all 强制单实例" '::' "${HY2_LISTEN_ADDRS[*]}"
chk "--bind-all → 拆分标志 0" '0' "$HY2_SPLIT_BY_IP"
BIND_ALL=""

echo
echo "=========== T10 tag 编号 build_node_tags ==========="
# 前缀优先用显式 --node-name；不给时自动识别机房城市（测试环境关掉外网查询）
export VPS_INIT_SKIP_GEO=1
NODE_NAME="东京 1T"; NODE_IPS=(1.1.1.1 2.2.2.2 2001:db8::1)
build_node_tags
chk "多 v4+v6 的 tag" '东京 1T v4.1-hy2 东京 1T v4.2-hy2 东京 1T v6-hy2' "${T_HY2[*]}"
chk "vless tag"       '东京 1T v4.1-vl 东京 1T v4.2-vl 东京 1T v6-vl' "${T_VL[*]}"
# 单地址同族不带序号
NODE_IPS=(1.1.1.1 2001:db8::1); build_node_tags
chk "单 v4+单 v6 不带序号" '东京 1T v4-hy2 东京 1T v6-hy2' "${T_HY2[*]}"
# 多个 v6 时用点号序号
NODE_IPS=(2001:db8::1 2001:db8::2 2001:db8::3); build_node_tags
chk "多 v6 用点号序号" '东京 1T v6.1-hy2 东京 1T v6.2-hy2 东京 1T v6.3-hy2' "${T_HY2[*]}"
# 未指定 --node-name 时前缀走自动识别（此处关掉了外网查询 → 回退 hostname）
# 用 shell 函数覆盖 hostname，让断言与真实主机名无关
hostname() { echo testnode; }
NODE_NAME=""; NODE_IPS=(1.1.1.1); build_node_tags
chk "无 node-name 时回退 hostname" "testnode v4-hy2" "${T_HY2[*]}"
NODE_NAME="东京 1T"
unset -f hostname

echo
echo "=========== T10b 机房位置识别工具 ==========="
chk "has_cjk 中文"   '1' "$(has_cjk "洛杉矶" && echo 1 || echo 0)"
chk "has_cjk 英文"   '0' "$(has_cjk "Chiyoda City" && echo 1 || echo 0)"
chk "has_cjk 空串"   '0' "$(has_cjk "" && echo 1 || echo 0)"
chk "去市后缀"       '大阪'     "$(trim_place_suffix '大阪市')"
chk "去府后缀"       '大阪'     "$(trim_place_suffix '大阪府')"
chk "去都后缀"       '东京'     "$(trim_place_suffix '东京都')"
chk "去州后缀"       '新泽西'   "$(trim_place_suffix '新泽西州')"
chk "两字不误伤"     '市'       "$(trim_place_suffix '市')"
chk "无后缀原样"     '洛杉矶'   "$(trim_place_suffix '洛杉矶')"
chk "json_pick city" '洛杉矶'   "$(json_pick '{"city":"洛杉矶","regionName":"加州"}' city)"
chk "json_pick 缺字段" ''      "$(json_pick '{"city":"洛杉矶"}' regionName)"

echo
echo "=========== T11 取值校验（die 在子 shell 中捕获） ==========="
rc() { ( "$@" ) >/dev/null 2>&1; echo $?; }
chk "端口 443 通过"      '0' "$(rc need_port --p 443)"
chk "端口 abc 拦截"      '1' "$(rc need_port --p abc)"
chk "端口 0 拦截"        '1' "$(rc need_port --p 0)"
chk "端口 70000 拦截"    '1' "$(rc need_port --p 70000)"
chk "时长 15s 通过"      '0' "$(rc need_duration --d 15s)"
chk "时长 15 拦截"       '1' "$(rc need_duration --d 15)"
chk "时长 1sec 拦截"     '1' "$(rc need_duration --d 1sec)"
HOP_RANGE="30000:50000"; chk "跳跃 A:B 通过"  '0' "$(rc need_hop_range)"
HOP_RANGE="30000-50000"; chk "跳跃连字符拦截" '1' "$(rc need_hop_range)"
HOP_RANGE="50000:30000"; chk "跳跃倒序拦截"   '1' "$(rc need_hop_range)"
HOP_RANGE="0:100";       chk "跳跃 0 端口拦截" '1' "$(rc need_hop_range)"
HOP_RANGE="";            chk "空跳跃放行"      '0' "$(rc need_hop_range)"
HY2_PORT=16407
HOP_RANGE="30000:50000"
# T5 从状态文件回填了 UUID="keep-me"（合法状态文件语义），这里换成合法 UUID 再校验
UUID="11111111-2222-4333-8444-555555555555"
chk "validate_settings 全通过" '0' "$(rc validate_settings)"
VLESS_PORT=abc; chk "validate_settings 拦非法端口" '1' "$(rc validate_settings)"
VLESS_PORT=443
chk "域名白名单拦截引号"  '1' "$(rc need_hostname --domain 'a"b.com')"
chk "域名白名单放行正常域" '0' "$(rc need_hostname --domain 'a.example.com')"
chk "UUID 白名单拦截"     '1' "$(rc is_uuid not-a-uuid)"
chk "UUID 白名单放行"     '0' "$(rc is_uuid 11111111-2222-4333-8444-555555555555)"
chk "速率白名单拦截空格"  '1' "$(rc is_rate '1000 mbit')"
chk "速率白名单放行"      '0' "$(rc is_rate 1000mbit)"
# tcpfit 的 shape --rate 用 Mbps 数字，is_rate 两种写法都要放行
chk "速率白名单放行纯数字(Mbps)" '0' "$(rc is_rate 1000)"
chk "速率白名单拦截非数字"  '1' "$(rc is_rate abc)"
# --tcp-bw 必须是正整数：0 会被 tcpfit 当成无效带宽（真校验入口在 validate_settings；
# 此前两行断言用 bash -c 测正则本身，是恒真伪断言 —— 已改为打真函数，并在 renders 层补 CLI 级场景）
chk "tcp-bw 拦截 0（validate_settings）"     '1' "$( ( TCP_BW=0; validate_settings ) >/dev/null 2>&1 && echo 0 || echo 1 )"
chk "tcp-bw 放行正整数（validate_settings）"  '0' "$( ( TCP_BW=1000; validate_settings ) >/dev/null 2>&1 && echo 0 || echo 1 )"
chk "sb-up-mbps 拦截非数字（validate_settings）" '1' "$( ( SB_UP_MBPS=abc; SB_DOWN_MBPS=500; validate_settings ) >/dev/null 2>&1 && echo 0 || echo 1 )"
chk "sb-down-mbps 拦截前导零（validate_settings）" '1' "$( ( SB_UP_MBPS=200; SB_DOWN_MBPS=0500; validate_settings ) >/dev/null 2>&1 && echo 0 || echo 1 )"
chk "sb-bandwidth 放行合法值（validate_settings）" '0' "$( ( SB_UP_MBPS=200; SB_DOWN_MBPS=500; validate_settings ) >/dev/null 2>&1 && echo 0 || echo 1 )"
TCP_BW=""
chk "REALITY_DEST 放行 IPv6" '0' "$(rc need_host --reality-dest 2001:db8::1)"

echo
echo "=========== T12 名称清洗与 IP 列表拆分 ==========="
chk "sanitize 去换行"   'ab' "$(sanitize_name $'a\nb')"
chk "sanitize 去制表"   'a b' "$(sanitize_name $'a\tb')"
chk "sanitize 去引号反斜杠美元" 'abcd' "$(sanitize_name 'a"b\c$d')"
split_ip_list " 1.2.3.4 , [2001:db8::1] ,,"; chk "split 去空格去方括号" '1.2.3.4 2001:db8::1' "${SPLIT_IPS[*]}"
split_ip_list ""; chk "split 空串安全" '0' "${#SPLIT_IPS[@]}"

echo
echo "=========== T13 JSON 构造器（统一转义 / 自动逗号 / 空值守卫） ==========="
chk "json_escape 引号"     'a\"b'   "$(json_escape 'a"b')"
chk "json_escape 反斜杠"   'a\\b'   "$(json_escape 'a\b')"
# 反斜杠必须先于引号处理：否则 a\"b 会被处理成 a\\"b（二次转义）
chk "json_escape 反斜杠优先" 'a\\\"b' "$(json_escape 'a\"b')"
chk "json_escape 制表符"   'a\tb'   "$(json_escape $'a\tb')"
chk "json_escape 换行"     'a\nb'   "$(json_escape $'a\nb')"
chk "json_escape 控制字符剔除" 'ab' "$(json_escape $'a\vb')"
chk "j_kv 基本"            '"k": "v"' "$(j_kv k v)"
chk "j_kv 值已转义"        '"k": "a\"b"' "$(j_kv k 'a"b')"
chk "j_lit 数字"           '"p": 443' "$(j_lit p 443)"
chk "j_lit 布尔"           '"e": true' "$(j_lit e true)"
chk "j_lit 拒绝前导零"      '1' "$(rc j_lit port 0443)"
chk "j_lit 接受 0"          '0' "$(rc j_lit port 0)"
chk "j_lit 接受负数"        '0' "$(rc j_lit x -5)"
chk "j_obj 单成员"         $'{\n    "a": 1\n}' "$(j_obj '' "$(j_lit a 1)")"
chk "j_obj 两成员自动逗号" $'{\n    "a": 1,\n    "b": 2\n}' "$(j_obj '' "$(j_lit a 1)" "$(j_lit b 2)")"
chk "j_obj 嵌套缩进"       $'{\n      "a": 1\n  }' "$(j_obj '  ' "$(j_lit a 1)")"
chk "j_arr 单元素"         $'[\n    "a"\n]' "$(j_arr '' '"a"')"
chk "j_arr 两元素"         $'[\n    "a",\n    "b"\n]' "$(j_arr '' '"a"' '"b"')"
# 空值守卫：宁可在这里明确报错，也不要吐出 "server_port": , 这种非法 JSON
chk "j_lit 拒绝空值"       '1' "$(rc j_lit port '')"
chk "j_lit 拒绝非数字"     '1' "$(rc j_lit port abc)"
chk "json_balance_ok 配平通过" '0' "$(json_balance_ok '{"a":[1,2],"b":"x"}' && echo 0 || echo 1)"
chk "json_balance_ok 抓未闭合" '1' "$(json_balance_ok '{"a":[1,2}' && echo 0 || echo 1)"
chk "json_balance_ok 抓字符串内裸换行" '1' "$(json_balance_ok $'{"a":"x\ny"}' && echo 0 || echo 1)"
# 转义引号不能误判成字符串结束，否则会把合法 JSON 报成非法
chk "json_balance_ok 识别 \\\" 转义" '0' "$(json_balance_ok '{"a":"x\"y"}' && echo 0 || echo 1)"
chk "json_balance_ok 识别结尾反斜杠转义" '0' "$(json_balance_ok '{"a":"x\\"}' && echo 0 || echo 1)"

echo
echo "=========== T14 下载封装（重试 / 缓存 / 原子落盘） ==========="
T14DIR="$SELF/t14"; rm -rf "$T14DIR"; mkdir -p "$T14DIR/bin" "$T14DIR/cache"
cat > "$T14DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
# 可控桩：T14_FAIL_UNTIL 决定"前几次失败"，调用次数记进 T14_LOG
echo call >> "$T14_LOG"
n=$(wc -l < "$T14_LOG" | tr -d ' ')
out=""; prev=""; url=""
for a in "$@"; do
    case "$prev" in -o) out="$a";; esac
    case "$a" in http://*|https://*) url="$a";; esac
    prev="$a"
done
if (( n <= ${T14_FAIL_UNTIL:-0} )); then
    echo "curl: (7) Failed to connect to ${url}" >&2
    exit 7
fi
if [[ -n $out ]]; then mkdir -p "$(dirname "$out")"; printf 'payload:%s' "$url" > "$out"
else printf 'payload:%s' "$url"; fi
exit 0
EOF
chmod +x "$T14DIR/bin/curl"
export PATH="$T14DIR/bin:$PATH"
export T14_LOG="$T14DIR/curl.log"
export T14_FAIL_UNTIL=0
CACHE_DIR="$T14DIR/cache"
FETCH_RETRIES=3
FETCH_BACKOFF=0

: > "$T14_LOG"
r=0; fetch_file "$T14DIR/dest/a.sh" "https://example.com/a.sh" >/dev/null 2>&1 || r=$?
chk "首次下载成功" '0' "$r"
chk "内容已落盘" 'payload:https://example.com/a.sh' "$(cat "$T14DIR/dest/a.sh")"
ca="$(fetch_cache_path 'https://example.com/a.sh')"
chk "同时写入缓存" '1' "$([[ -s $ca ]] && echo 1 || echo 0)"
# 缓存键必须带 URL 指纹，否则不同站点上的同名文件会互相污染缓存（静默命中别人的内容）
chk "同名不同站的缓存键不同" '1' \
    "$([[ "$(fetch_cache_path 'https://example.com/x.sh')" != "$(fetch_cache_path 'https://other.example.org/x.sh')" ]] && echo 1 || echo 0)"
chk "同一 URL 的缓存键稳定" '1' \
    "$([[ "$(fetch_cache_path 'https://example.com/x.sh')" == "$(fetch_cache_path 'https://example.com/x.sh')" ]] && echo 1 || echo 0)"

: > "$T14_LOG"
fetch_file "$T14DIR/dest2/a.sh" "https://example.com/a.sh" >/dev/null 2>&1
chk "命中缓存时不再发起网络请求" '0' "$(wc -l < "$T14_LOG" | tr -d ' ')"
chk "缓存内容已复制到新目标（目标目录不存在也成立）" 'payload:https://example.com/a.sh' "$(cat "$T14DIR/dest2/a.sh" 2>/dev/null)"

rm -rf "$T14DIR/cache"; T14_FAIL_UNTIL=2; : > "$T14_LOG"
r=0; fetch_file "$T14DIR/dest/b.sh" "https://example.com/b.sh" >/dev/null 2>&1 || r=$?
chk "前两次失败后第三次成功" '0' "$r"
chk "恰好尝试 3 次" '3' "$(wc -l < "$T14_LOG" | tr -d ' ')"

rm -rf "$T14DIR/cache"; T14_FAIL_UNTIL=99; : > "$T14_LOG"
r=0; fetch_file "$T14DIR/dest/c.sh" "https://example.com/c.sh" >/dev/null 2>&1 || r=$?
chk "全部失败时返回 1" '1' "$r"
chk "失败后不残留 .part 半成品" '0' "$(ls -A "$T14DIR/dest" 2>/dev/null | grep -c '\.part$' || true)"
chk "失败后目标文件不存在" '0' "$([[ -e $T14DIR/dest/c.sh ]] && echo 1 || echo 0)"

T14_FAIL_UNTIL=0; : > "$T14_LOG"
chk "fetch_stdout 输出内容" 'payload:https://example.com/s.sh' "$(fetch_stdout https://example.com/s.sh 2>/dev/null)"
T14_FAIL_UNTIL=99
r=0; fetch_stdout https://example.com/x.sh >/dev/null 2>&1 || r=$?
chk "fetch_stdout 失败时无输出且返回非 0" '1' "$r"
PATH="${PATH#"$T14DIR/bin:"}"; export PATH
CACHE_DIR="/var/cache/vps-init"

echo
echo "=========== T15 状态值转义往返 ==========="
chk "escape/unescape 引号"   'a"b'   "$(state_unescape "$(state_escape 'a"b')")"
chk "escape/unescape 反斜杠" 'a\b'   "$(state_unescape "$(state_escape 'a\b')")"
chk "escape/unescape 混合"   'a\"b\c' "$(state_unescape "$(state_escape 'a\"b\c')")"
chk "escape 去掉换行"        'ab'    "$(state_escape $'a\nb')"
chk "STATE_KEYS 无重复"      '0'     "$(printf '%s\n' "${STATE_KEYS[@]}" | sort | uniq -d | wc -l | tr -d ' ')"
STATE_DIR="$SELF/state2"; STATE_FILE="$STATE_DIR/state.env"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
WEB_PAGE='/tmp/a"b.txt'; NODE_NAME='x\y"z'
save_state
chk "状态文件已写入" '1' "$([[ -s $STATE_FILE ]] && echo 1 || echo 0)"
WEB_PAGE=""; NODE_NAME=""; declare -A CLI_SET=(); load_state
chk "带引号的值往返一致"     '/tmp/a"b.txt' "$WEB_PAGE"
chk "反斜杠+引号的值往返一致" 'x\y"z'       "$NODE_NAME"
WEB_PAGE=""; NODE_NAME=""
save_state
chk "空值写为引号空串（读回来仍是空）" '1' "$(grep -c '^WEB_PAGE=""$' "$STATE_FILE" || true)"
declare -A CLI_SET=(); WEB_PAGE="sentinel"; load_state
chk "空值往返后仍为空" '' "$WEB_PAGE"

echo
echo "=========== T16 NAT 机型检测与固定端口适配 ==========="
chk "need_nat_ports 合法 A:B"       '0' "$(rc need_nat_ports 20000:20020)"
chk "need_nat_ports 单端口通过"     '0' "$(rc need_nat_ports 30443)"
chk "need_nat_ports 离散端口通过"   '0' "$(rc need_nat_ports 30022,30443,30444)"
chk "need_nat_ports 段+单端口通过"  '0' "$(rc need_nat_ports 20000:20020,30443)"
chk "need_nat_ports 倒序拦截"       '1' "$(rc need_nat_ports 30000:20000)"
chk "need_nat_ports 空项拦截"       '1' "$(rc need_nat_ports '30443,,30444')"
chk "need_nat_ports 越界拦截"       '1' "$(rc need_nat_ports 70000)"
chk "need_nat_v4_services 合法"     '0' "$(rc need_nat_v4_services 'vless,hy2')"
chk "need_nat_v4_services 非法拦截" '1' "$(rc need_nat_v4_services 'dns')"
chk "parse_nat_map 合法映射"    '0' "$(rc parse_nat_map 'vless=30443,hy2=30444')"
chk "parse_nat_map 空串放行"    '0' "$(rc parse_nat_map '')"
chk "parse_nat_map 未知服务拦截" '1' "$(rc parse_nat_map 'foo=123')"
chk "parse_nat_map 缺等号拦截"   '1' "$(rc parse_nat_map 'vless')"
chk "parse_nat_map 非法端口拦截" '1' "$(rc parse_nat_map 'vless=99999')"
chk "rotate_old_baks 只保留最新 5 份" '5' \
    "$( mkdir -p "$SELF/rot"; rm -f "$SELF/rot"/*.bak 2>/dev/null; \
        for i in 1 2 3 4 5 6 7; do printf x > "$SELF/rot/b.2026010${i}-000000.bak"; done; \
        rotate_old_baks "$SELF/rot/*.bak"; ls -1 "$SELF/rot"/*.bak 2>/dev/null | wc -l )"
rm -rf "$SELF/rot"
chk "parse_nat_map6 共用外部端口警告" '1' \
    "$( parse_nat_map6 'vless=31443,hy2=31443' 2>&1 | grep -c '被多个服务共用' )"
chk "parse_nat_map6 各端口独立时无警告" '0' \
    "$( parse_nat_map6 'vless=31443,hy2=31444' 2>&1 | grep -c '被多个服务共用' )"
chk "parse_nat_map 共用外部端口警告" '1' \
    "$( parse_nat_map 'vless=30443,hy2=30443' 2>&1 | grep -c '被多个服务共用' )"
chk "parse_nat_map 合法共用（只 ssh）不误报 v6 表" '0' \
    "$( parse_nat_map6 'ssh=31022,vless=31443' 2>&1 | grep -c '被多个服务共用' )"
chk "detect_nat 私网卡 → NAT" '1' \
    "$( collect_local_addrs() { printf '%s\n' '10.0.0.5'; }; BIND_MAP=(); \
        NAT_MODE=auto; NAT_PORTS=''; NAT_MAP=''; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; detect_nat; printf '%s' "$NAT_ACTIVE" )"
chk "detect_nat 公网直挂 → 非 NAT" '0' \
    "$( collect_local_addrs() { printf '%s\n' '1.2.3.4'; }; BIND_MAP=(); \
        NAT_MODE=auto; NAT_PORTS=''; NAT_MAP=''; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; detect_nat; printf '%s' "$NAT_ACTIVE" )"
chk "detect_nat --no-nat 覆盖" '0' \
    "$( collect_local_addrs() { printf '%s\n' '10.0.0.5'; }; BIND_MAP=(); \
        NAT_MODE=off; NAT_PORTS=''; NAT_MAP=''; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; detect_nat; printf '%s' "$NAT_ACTIVE" )"
chk "detect_nat BIND_MAP 非空也是佐证" '1' \
    "$( collect_local_addrs() { printf '%s\n' '2001:db8::1'; }; \
        declare -A BIND_MAP=(); BIND_MAP[1.2.3.4]='10.0.0.5'; \
        NAT_MODE=auto; NAT_PORTS=''; NAT_MAP=''; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; detect_nat; printf '%s' "$NAT_ACTIVE" )"
chk "client_port_for NAT+v4 → 外部端口" '30443' \
    "$( NAT_ACTIVE=1; parse_nat_map 'vless=30443' >/dev/null 2>&1; VLESS_PORT=443; client_port_for vless 1.2.3.4 )"
chk "client_port_for NAT+v6 → 内部端口" '443' \
    "$( NAT_ACTIVE=1; parse_nat_map 'vless=30443' >/dev/null 2>&1; VLESS_PORT=443; client_port_for vless 2001:db8::1 )"
chk "client_port_for 非 NAT → 内部端口" '443' \
    "$( NAT_ACTIVE=0; parse_nat_map 'vless=30443' >/dev/null 2>&1; VLESS_PORT=443; client_port_for vless 1.2.3.4 )"
chk "client_port_for 内外同号 → 内部端口" '16407' \
    "$( NAT_ACTIVE=1; parse_nat_map '' >/dev/null 2>&1; HY2_PORT=16407; client_port_for hy2 1.2.3.4 )"
chk "client_port_for 省略 ip 视为 v4" '30022' \
    "$( NAT_ACTIVE=1; parse_nat_map 'ssh=30022' >/dev/null 2>&1; SSH_PORT=22; client_port_for ssh )"
chk "init_nat_for_render 关闭默认跳跃" '1:' \
    "$( NAT_MODE=force; NAT_PORTS=''; NAT_MAP=''; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; \
        CLI_SET=(); HOP_RANGE='30000:50000'; \
        init_nat_for_render >/dev/null; printf '%s:%s' "$NAT_ACTIVE" "$HOP_RANGE" )"
chk "init_nat_for_render v6 全开放保留跳跃" '1:30000:50000' \
    "$( NAT_MODE=force; NAT_PORTS=''; NAT_MAP=''; NAT_V6_OPEN=1; NAT_V4_SERVICES=''; \
        CLI_SET=(); HOP_RANGE='30000:50000'; \
        init_nat_for_render >/dev/null; printf '%s:%s' "$NAT_ACTIVE" "$HOP_RANGE" )"
chk "hop_range_for_ip 非 NAT 全族生效" '30000:50000' \
    "$( NAT_ACTIVE=0; NAT_V6_OPEN=0; HOP_RANGE='30000:50000'; hop_range_for_ip 1.2.3.4 )"
chk "hop_range_for_ip 整机受限 NAT 全族为空" '' \
    "$( NAT_ACTIVE=1; NAT_V6_OPEN=0; HOP_RANGE='30000:50000'; hop_range_for_ip 2001:db8::1 )"
chk "hop_range_for_ip v6 全开放：v6 保留" '30000:50000' \
    "$( NAT_ACTIVE=1; NAT_V6_OPEN=1; HOP_RANGE='30000:50000'; hop_range_for_ip 2001:db8::1 )"
chk "hop_range_for_ip v6 全开放：v4 单端口" '' \
    "$( NAT_ACTIVE=1; NAT_V6_OPEN=1; HOP_RANGE='30000:50000'; hop_range_for_ip 1.2.3.4 )"
chk "nat_ip_needs v4 只留 vless" '1:0' \
    "$( NAT_ACTIVE=1; NAT_V4_SERVICES='vless'; \
        printf '%s:%s' "$(nat_ip_needs 1.2.3.4 vless && echo 1 || echo 0)" \
                       "$(nat_ip_needs 1.2.3.4 hy2 && echo 1 || echo 0)" )"
chk "nat_ip_needs 不影响 v6" '1' \
    "$( NAT_ACTIVE=1; NAT_V4_SERVICES='vless'; nat_ip_needs 2001:db8::1 hy2 && echo 1 || echo 0 )"
chk "nat_ip_needs 不影响占位符" '1' \
    "$( NAT_ACTIVE=1; NAT_V4_SERVICES='vless'; nat_ip_needs '<服务器IP>' hy2 && echo 1 || echo 0 )"
chk "nat_ports_contains 离散端口命中" '0' \
    "$( NAT_PORTS='30022,30443,30444'; rc nat_ports_contains 30443 )"
chk "nat_ports_contains 端口段内命中" '0' \
    "$( NAT_PORTS='20000:20020,30443'; rc nat_ports_contains 20010 )"
chk "nat_ports_contains 清单外端口被拒" '1' \
    "$( NAT_PORTS='30022,30443,30444'; rc nat_ports_contains 30445 )"
chk "apply_nat_adaptation 保持现有 SSH 端口" '22' \
    "$( collect_local_addrs() { printf '%s\n' '10.0.0.5'; }; BIND_MAP=(); CLI_SET=(); \
        sshd() { return 1; }; ss() { return 1; }; NAT_MODE=auto; NAT_PORTS=''; NAT_MAP=''; \
        NAT_V6_OPEN=0; NAT_V4_SERVICES=''; HOP_RANGE=''; \
        VLESS_PORT=443; HY2_PORT=16407; FALLBACK_PORT=8443; SSH_PORT=51736; \
        apply_nat_adaptation >/dev/null 2>&1; printf '%s' "$SSH_PORT" )"
chk "apply_nat_adaptation v6 全开放保留跳跃" '30000:50000' \
    "$( collect_local_addrs() { printf '%s\n' '10.0.0.5' '2001:db8::1'; }; BIND_MAP=(); CLI_SET=(); \
        NAT_MODE=auto; NAT_PORTS='30443'; NAT_MAP=''; NAT_V6_OPEN=1; NAT_V4_SERVICES=''; \
        HOP_RANGE='30000:50000'; \
        VLESS_PORT=443; HY2_PORT=16407; FALLBACK_PORT=8443; SSH_PORT=22; \
        apply_nat_adaptation >/dev/null 2>&1; printf '%s' "$HOP_RANGE" )"
chk "mark_cli --nat 映射到 NAT_MODE" '1' \
    "$( unset 'CLI_SET[NAT_MODE]'; mark_cli --nat; [[ -n ${CLI_SET[NAT_MODE]:-} ]] && echo 1 || echo 0 )"
chk "mark_cli --no-nat-v6-open 映射到 NAT_V6_OPEN" '1' \
    "$( unset 'CLI_SET[NAT_V6_OPEN]'; mark_cli --no-nat-v6-open; \
        [[ -n ${CLI_SET[NAT_V6_OPEN]:-} ]] && echo 1 || echo 0 )"
chk "mark_cli --nat-v4-services 映射到 NAT_V4_SERVICES" '1' \
    "$( unset 'CLI_SET[NAT_V4_SERVICES]'; mark_cli --nat-v4-services; \
        [[ -n ${CLI_SET[NAT_V4_SERVICES]:-} ]] && echo 1 || echo 0 )"
chk "NAT 参数已进 STATE_KEYS" '1' \
    "$( [[ " ${STATE_KEYS[*]} " == *' NAT_MAP '* && " ${STATE_KEYS[*]} " == *' NAT_V6_OPEN '* \
          && " ${STATE_KEYS[*]} " == *' NAT_V4_SERVICES '* ]] && echo 1 || echo 0 )"

echo
echo "=========== T17 交互式分族端口配置 ==========="
chk "nat_join_port_specs 拼接并跳过空项" '20000:20020,30443' \
    "$( nat_join_port_specs '20000:20020' '' ' 30443 ' )"
chk "need_nat_ports 离散端口通过" '0' "$(rc need_nat_ports 30022,30443 --nat-v6-ports)"
chk "need_nat_ports 越界被拒" '1' "$(rc need_nat_ports 70000 --nat-v6-ports)"
chk "parse_nat_map6 合法映射" '0' "$(rc parse_nat_map6 'vless=31443,hy2=31444')"
chk "parse_nat_map6 未知服务被拒" '1' "$(rc parse_nat_map6 'foo=31443')"
chk "parse_nat_map6 端口非法被拒" '1' "$(rc parse_nat_map6 'vless=abc')"
chk "v6 受限 → 用 v6 外部端口" '31443' \
    "$( NAT_ACTIVE=1; NAT_V6_OPEN=0; NAT_V4_OPEN=0; parse_nat_map6 'vless=31443' >/dev/null 2>&1; \
        VLESS_PORT=443; client_port_for vless 2001:db8::1 )"
chk "v4 全开放 → 不套 v4 映射" '443' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=1; NAT_V6_OPEN=0; parse_nat_map 'vless=30443' >/dev/null 2>&1; \
        VLESS_PORT=443; client_port_for vless 1.2.3.4 )"
chk "v6 全开放 → 不套 v6 映射" '443' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=1; parse_nat_map6 'vless=31443' >/dev/null 2>&1; \
        VLESS_PORT=443; client_port_for vless 2001:db8::1 )"
chk "v4 全开放 → v4 保留跳跃" '30000:50000' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=1; NAT_V6_OPEN=0; HOP_RANGE='30000:50000'; hop_range_for_ip 1.2.3.4 )"
chk "v4 全开放 → v6 受限不跳跃" '' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=1; NAT_V6_OPEN=0; HOP_RANGE='30000:50000'; hop_range_for_ip 2001:db8::1 )"
chk "v6 services 只留 vless" '1:0' \
    "$( NAT_ACTIVE=1; NAT_V6_OPEN=0; NAT_V4_OPEN=0; NAT_V6_SERVICES='vless'; \
        printf '%s:%s' "$(nat_ip_needs 2001:db8::1 vless && echo 1 || echo 0)" \
                       "$(nat_ip_needs 2001:db8::1 hy2 && echo 1 || echo 0)" )"
chk "v6 services 不影响 v4" '1' \
    "$( NAT_ACTIVE=1; NAT_V6_OPEN=0; NAT_V4_OPEN=0; NAT_V6_SERVICES='vless'; \
        nat_ip_needs 1.2.3.4 hy2 && echo 1 || echo 0 )"
chk "两族都全开放 → 按非 NAT 机" '0' \
    "$( collect_local_addrs() { printf '%s\n' '10.0.0.5'; }; BIND_MAP=(); \
        NAT_MODE=auto; NAT_PORTS=''; NAT_MAP=''; NAT_V6_PORTS=''; NAT_V6_MAP=''; \
        NAT_V4_OPEN=1; NAT_V6_OPEN=1; NAT_V4_SERVICES=''; NAT_V6_SERVICES=''; \
        detect_nat; printf '%s' "$NAT_ACTIVE" )"
chk "init_nat_for_render v4 全开放保留跳跃" '30000:50000' \
    "$( NAT_MODE=auto; NAT_PORTS=''; NAT_MAP=''; NAT_V6_PORTS=''; NAT_V6_MAP=''; \
        NAT_V4_OPEN=1; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; NAT_V6_SERVICES=''; CLI_SET=(); \
        HOP_RANGE='30000:50000'; init_nat_for_render >/dev/null; printf '%s' "$HOP_RANGE" )"
chk "apply_nat_adaptation v4 全开放保留跳跃" '30000:50000' \
    "$( collect_local_addrs() { printf '%s\n' '1.2.3.4' '2001:db8::1'; }; BIND_MAP=(); CLI_SET=(); \
        NAT_MODE=auto; NAT_PORTS=''; NAT_MAP=''; NAT_V6_PORTS='31443'; NAT_V6_MAP=''; \
        NAT_V4_OPEN=1; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; NAT_V6_SERVICES=''; HOP_RANGE='30000:50000'; \
        VLESS_PORT=443; HY2_PORT=16407; FALLBACK_PORT=8443; SSH_PORT=22; \
        apply_nat_adaptation >/dev/null 2>&1; printf '%s' "$HOP_RANGE" )"
chk "nat_port_report 受限族无 services 仍返回 0" '0' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=0; NAT_V4_SERVICES=''; NAT_V6_SERVICES=''; \
        nat_port_report >/dev/null 2>&1; printf '%s' "$?" )"
chk "mark_cli --no-nat-v4-open 映射" '1' \
    "$( unset 'CLI_SET[NAT_V4_OPEN]'; mark_cli --no-nat-v4-open; \
        [[ -n ${CLI_SET[NAT_V4_OPEN]:-} ]] && echo 1 || echo 0 )"
chk "向导开关不进 STATE_KEYS" '0' \
    "$( [[ " ${STATE_KEYS[*]} " == *' NAT_WIZARD '* ]] && echo 1 || echo 0 )"
chk "新分族参数已进 STATE_KEYS" '1' \
    "$( [[ " ${STATE_KEYS[*]} " == *' NAT_V4_OPEN '* && " ${STATE_KEYS[*]} " == *' NAT_V6_PORTS '* \
          && " ${STATE_KEYS[*]} " == *' NAT_V6_MAP '* && " ${STATE_KEYS[*]} " == *' NAT_V6_SERVICES '* ]] \
        && echo 1 || echo 0 )"

echo
echo "=========== T18 单端口只够 SSH（ssh-only） ==========="
chk "need_nat_v4_services 接受 ssh-only" '0' \
    "$( need_nat_v4_services 'ssh-only' >/dev/null 2>&1; printf '%s' "$?" )"
chk "need_nat_v6_services 接受 ssh-only" '0' \
    "$( need_nat_v6_services 'ssh-only' >/dev/null 2>&1; printf '%s' "$?" )"
chk "ssh-only 与 vless 混用被拒" '1' \
    "$( ( need_nat_v4_services 'ssh-only,vless' ) >/dev/null 2>&1; rc=$?; [[ $rc -ne 0 ]] && echo 1 || echo 0 )"
chk "v6 ssh-only 与 hy2 混用被拒" '1' \
    "$( ( need_nat_v6_services 'hy2,ssh-only' ) >/dev/null 2>&1; rc=$?; [[ $rc -ne 0 ]] && echo 1 || echo 0 )"
chk "v4 ssh-only → 两个协议都不生成节点" '0:0' \
    "$( NAT_ACTIVE=1; NAT_V4_SERVICES='ssh-only'; printf '%s:%s' \
        "$(nat_ip_needs 1.2.3.4 vless && echo 1 || echo 0)" \
        "$(nat_ip_needs 1.2.3.4 hy2 && echo 1 || echo 0)" )"
chk "v6 ssh-only → v6 IP 不生成节点" '0' \
    "$( NAT_ACTIVE=1; NAT_V6_SERVICES='ssh-only'; \
        nat_ip_needs 2001:db8::1 vless && echo 1 || echo 0 )"
chk "v4 ssh-only → 占位符 IP 也不生成节点" '0' \
    "$( NAT_ACTIVE=1; NAT_V4_SERVICES='ssh-only'; \
        nat_ip_needs '<服务器IP>' vless && echo 1 || echo 0 )"
chk "一族 ssh-only 不影响另一族" '1' \
    "$( NAT_ACTIVE=1; NAT_V4_SERVICES='ssh-only'; \
        nat_ip_needs 2001:db8::1 hy2 && echo 1 || echo 0 )"
chk "单端口仅 SSH 时给出「只够 SSH」告警与迁 SSH 建议" '1' \
    "$( collect_local_addrs() { printf '%s\n' '10.0.0.5' '2001:db8::1'; }; BIND_MAP=(); \
        CLI_SET=(); CLI_SET[SSH_PORT]=1; NAT_MODE=force; NAT_PORTS='30022'; NAT_MAP='ssh=30022'; \
        NAT_V6_PORTS=''; NAT_V6_MAP=''; NAT_V4_OPEN=0; NAT_V6_OPEN=1; \
        NAT_V4_SERVICES=''; NAT_V6_SERVICES=''; HOP_RANGE=''; \
        VLESS_PORT=443; HY2_PORT=16407; FALLBACK_PORT=8443; SSH_PORT=30022; \
        apply_nat_adaptation 2>&1 | grep -c '只够 SSH' )"

echo
echo "=========== T19 整机只做管理（MANAGE_ONLY） ==========="
chk "MANAGE_ONLY 已进 STATE_KEYS（重跑沿用）" '1' \
    "$( [[ " ${STATE_KEYS[*]} " == *' MANAGE_ONLY '* ]] && echo 1 || echo 0 )"
chk "MANAGE_ONLY_ALLOW 只放行模块 1/2/4/10" '1 1 0 1 0 0 0 0 0 1' "${MANAGE_ONLY_ALLOW[*]}"
# 关键回归：必须在当前 shell 生效，绝不能改成 "$(apply_manage_only_modules)"（子 shell 会吞掉修改）
MOD_ON=(1 1 1 1 1 1 1 1 1 1)
apply_manage_only_modules
chk "裁剪在当前 shell 生效（防子 shell 回归）" '1 1 0 1 0 0 0 0 0 1' "${MOD_ON[*]}"
chk "取消 6 个代理相关模块" '6' "$MANAGE_ONLY_DROPPED"
apply_manage_only_modules
chk "重复裁剪幂等" '1 1 0 1 0 0 0 0 0 1' "${MOD_ON[*]}"
chk "重复裁剪 dropped=0" '0' "$MANAGE_ONLY_DROPPED"
MOD_ON=(1 0 0 1 0 0 0 0 0 0)
apply_manage_only_modules
chk "--modules 1,4 不被强加管理模块" '1 0 0 1 0 0 0 0 0 0' "${MOD_ON[*]}"
MOD_ON=(1 1 1 1 1 1 1 1 1 1)
chk "管理-only 收尾与状态视图函数已定义" '1' \
    "$( declare -F manage_only_finish >/dev/null && declare -F show_manage_status >/dev/null && echo 1 || echo 0 )"
chk "MANAGE_ONLY=1 时两族 ssh-only 不再被拦" '0' \
    "$( MANAGE_ONLY=1; NAT_V4_SERVICES='ssh-only'; NAT_V6_SERVICES='ssh-only'; \
        die_if_no_proxy_family >/dev/null 2>&1; printf '%s' "$?" )"
chk "MANAGE_ONLY=0 时两族 ssh-only 仍被拦" '1' \
    "$( MANAGE_ONLY=0; NAT_V4_SERVICES='ssh-only'; NAT_V6_SERVICES='ssh-only'; \
        ( die_if_no_proxy_family ) >/dev/null 2>&1; rc=$?; [[ $rc -ne 0 ]] && echo 1 || echo 0 )"
chk "MANAGE_ONLY=1 时 NAT 适配短路（不发代理端口规则）" '1' \
    "$( MANAGE_ONLY=1; NAT_MODE=force; NAT_MAP=''; NAT_V6_MAP=''; CLI_SET=(); \
        CLI_SET[SSH_PORT]=1; SSH_PORT=22; NAT_PORTS='30022'; NAT_V6_PORTS=''; \
        apply_nat_adaptation 2>&1 | grep -q '跳过 NAT 代理端口适配' && echo 1 || echo 0 )"
chk "MANAGE_ONLY=1 时仍保住 NAT 机现有 SSH 端口" '22' \
    "$( MANAGE_ONLY=1; NAT_MODE=force; NAT_MAP=''; NAT_V6_MAP=''; CLI_SET=(); \
        SSH_PORT=51736; NAT_PORTS='30022'; NAT_V6_PORTS=''; \
        current_ssh_port() { printf '22'; }; \
        apply_nat_adaptation >/dev/null 2>&1; printf '%s' "$SSH_PORT" )"
chk "nat_port_report 对 ssh-only 族只列 SSH" '1' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=1; NAT_PORTS='30022'; NAT_V4_SERVICES='ssh-only'; \
        NAT_EXT=(); NAT_EXT6=(); VLESS_PORT=443; HY2_PORT=16407; FALLBACK_PORT=8443; SSH_PORT=30022; \
        nat_port_report 2>/dev/null | grep -c '唯一需要转发的端口' )"

echo "=========== T20 分族 SSH 端口 / 机房识别 / tcpfit ==========="
chk "v4 受限 SSH 外部端口与 v6 内部端口不同" '20017/51736' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=1; parse_nat_map 'ssh=20017' >/dev/null 2>&1; \
        SSH_PORT=51736; printf '%s/%s' "$(ssh_port_for_family 4)" "$(ssh_port_for_family 6)" )"
chk "v6 受限时用 v6 自己的 SSH 外部端口" '31022' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=1; NAT_V6_OPEN=0; parse_nat_map6 'ssh=31022' >/dev/null 2>&1; \
        SSH_PORT=51736; ssh_port_for_family 6 )"
chk "v6 全开放时防火墙只放内部 SSH 端口" '51736' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=1; parse_nat_map 'ssh=20017' >/dev/null 2>&1; \
        SSH_PORT=51736; ssh_ports_for_family 6 | tr '\n' ' ' | sed 's/ $//' )"
chk "非 NAT 时 family_state_desc 判定全开放" '端口全开放（按原配置）' \
    "$( NAT_ACTIVE=0; MANAGE_ONLY=0; NAT_V4_SERVICES=''; NAT_V6_SERVICES=''; family_state_desc 4 )"
chk "ssh_access_report 两族同端口时只输出一行" '1' \
    "$( NAT_ACTIVE=0; MANAGE_ONLY=0; SSH_PORT=51736; NODE_IPS=(); \
        ssh_access_report | wc -l | tr -d ' ' )"
chk "ssh_access_report 明确标出只做管理的族" '1' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=1; MANAGE_ONLY=0; \
        NAT_V4_SERVICES='ssh-only'; NAT_V6_SERVICES=''; parse_nat_map 'ssh=20017' >/dev/null 2>&1; \
        SSH_PORT=51736; NODE_IPS=('1.2.3.4' '2001:db8::1'); \
        _r="$(ssh_access_report)"; [[ $_r == *'该族只做管理'* ]] && echo 1 || echo 0 )"
chk "family_runs_proxy 与 MANAGE_ONLY_ALLOW 白名单一致" '1' \
    "$( MANAGE_ONLY=0; NAT_V4_SERVICES='ssh-only'; NAT_V6_SERVICES=''; \
        _v4=0; _v6=0; family_runs_proxy 4 || _v4=1; family_runs_proxy 6 || _v6=1; \
        [[ $_v4 -eq 1 && $_v6 -eq 0 ]] && echo 1 || echo 0 )"
chk "json_pick 同时兼容紧凑与带空格 JSON" 'Tokyo/Osaka' \
    "$( printf '%s/%s' "$(json_pick '{"city":"Tokyo"}' city)" \
        "$(json_pick '{ "city" : "Osaka", "region": "Osaka" }' city)" )"
chk "usable_place 拒绝 unknown / 空 / 连字符" '1' \
    "$( ! usable_place 'Unknown' && ! usable_place '' && ! usable_place '-' && usable_place '大阪' && echo 1 || echo 0 )"
chk "pick_place 退回中文 region 并去行政后缀" '大阪' \
    "$( pick_place '' '大阪府' )"
chk "VPS_INIT_SKIP_GEO=1 时 detect_location 直接失败" '1' \
    "$( VPS_INIT_SKIP_GEO=1; detect_location '1.2.3.4' >/dev/null 2>&1; printf '%s' "$?" )"
chk "LOC_ASK_ENABLED 默认 0（渲染路径不弹输入）" '0' "${LOC_ASK_ENABLED:-0}"
chk "node_prefix 在开关关闭时静默回退 hostname" '1' \
    "$( VPS_INIT_SKIP_GEO=1; NODE_NAME=''; LOC_NAME=''; LOC_DONE=0; LOC_ASK_ENABLED=0; \
        NODE_PREFIX_RESULT=''; node_prefix '1.2.3.4' >/dev/null; \
        [[ -n ${NODE_PREFIX_RESULT:-} && -z ${NODE_NAME:-} ]] && echo 1 || echo 0 )"
chk "build_node_tags 在当前 shell 取前缀（手动输入不会被子 shell 吃掉）" '1' \
    "$( declare -f build_node_tags | grep -qF 'NODE_PREFIX_RESULT' && \
        ! declare -f build_node_tags | grep -qF 'prefix="$(node_prefix' && echo 1 || echo 0 )"
chk "m_tcp 归一化旧速率写法" '1' \
    "$( declare -f m_tcp | grep -qF 'rate="${rate%%' && echo 1 || echo 0 )"
chk "m_tcp 校验 VERSION 后才安装" '1' \
    "$( declare -f m_tcp | grep -qF '无法确认版本' && echo 1 || echo 0 )"
chk "m_firewall 对只做管理族跳过代理端口" '1' \
    "$( declare -f m_firewall | grep -cF 'proxy_ok -eq 1' >/dev/null && echo 1 || echo 0 )"
chk "m_summary 用代理主地址而非 NODE_IPS[0]" '1' \
    "$( declare -f m_summary | grep -qF 'proxy_primary' && echo 1 || echo 0 )"
# 单跑模块 9 且无任何凭据时：m_summary 必须拒绝渲染（否则产出凭据空壳交付文件）
# 注意：die 会 exit，直接放在 $() 里会终止整个命令替换 —— 必须套两层子壳取回退出码
chk "m_summary 无凭据时拒绝渲染" '1' \
    "$( ( UUID=''; REALITY_PUB=''; SHORT_ID=''; HY2_PW=''; OBFS_PW=''; MANAGE_ONLY=0; \
          STATE_FILE='state.env'; m_summary >/dev/null 2>&1 ); echo $? )"
# doctor 的 getent 数据库名必须是 ahostsv4 / ahostsv6（ahosts4 不是合法数据库名）
chk "doctor 使用 ahostsv4/ahostsv6 数据库名" '1' \
    "$( declare -f cmd_doctor | grep -qF 'ahostsv${fam}' && echo 1 || echo 0 )"
chk "doctor 不再使用非法的 ahosts4 写法" '0' \
    "$( declare -f cmd_doctor | grep -cF 'ahosts${fam}' )"
chk "node_prefix 识别失败时交互询问并写入 NODE_NAME" '1' \
    "$( VPS_INIT_SKIP_GEO=1; NODE_NAME=''; LOC_NAME=''; LOC_DONE=0; LOC_ASK_ENABLED=1; \
        NODE_PREFIX_RESULT=''; SAVE_SEEN=''; \
        stdin_is_tty() { return 0; }; ask() { printf '香港'; }; \
        save_state() { SAVE_SEEN=${NODE_NAME:-}; return 0; }; warn() { :; }; info() { :; }; \
        node_prefix '1.2.3.4' >/dev/null; \
        [[ ${NODE_PREFIX_RESULT:-} == '香港' && ${NODE_NAME:-} == '香港' && $SAVE_SEEN == '香港' ]] && echo 1 || echo 0 )"
chk "非 TTY 时即使开关打开也不弹输入" '1' \
    "$( VPS_INIT_SKIP_GEO=1; NODE_NAME=''; LOC_NAME=''; LOC_DONE=0; LOC_ASK_ENABLED=1; \
        NODE_PREFIX_RESULT=''; \
        stdin_is_tty() { return 1; }; ask() { printf '不该被调用'; }; \
        save_state() { return 0; }; warn() { :; }; info() { :; }; \
        node_prefix '1.2.3.4' >/dev/null; \
        [[ ${NODE_PREFIX_RESULT:-} != '不该被调用' && -z ${NODE_NAME:-} ]] && echo 1 || echo 0 )"

echo "=========== T21 客户端 server 使用域名 ==========="
# 把渲染所需的全局量一次性备齐，避免依赖前面用例的残留值（unit.sh 保留 -u）。
_t21_env() {
    CLIENT_DOMAIN='node.example.com'; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''
    CLIENT_DOMAIN_FORCE_IP=0; DOMAIN=''
    NODE_IPS=('1.2.3.4' '2001:db8::1')
    VLESS_PORT=443; HY2_PORT=16407; FALLBACK_PORT=8443; SSH_PORT=51736
    UUID='11111111-2222-4333-8444-555555555555'
    REALITY_SNI='www.microsoft.com'; REALITY_PUB='PUB-KEY_123'; SHORT_ID='0123456789abcdef'
    REALITY_DEST='www.microsoft.com'; REALITY_DEST_PORT=443
    CERT_CN='bing.com'; CERT_HASH=''; HY2_PW='p+q/r=s'; OBFS_PW='o+q/r=s'
    NAT_ACTIVE=0; NAT_V4_OPEN=1; NAT_V6_OPEN=1; NAT_V4_SERVICES=''; NAT_V6_SERVICES=''
    HOP_RANGE=''; HOP_INTERVAL=''; HOP_INTERVAL_MAX=''
    TCP_KEEP_ALIVE=''; TCP_KEEP_ALIVE_INTERVAL=''; UP_MBPS=''; DOWN_MBPS=''
    MANAGE_ONLY=0; NAT_MODE='off'; NAT_PORTS=''; NAT_MAP=''; NAT_V6_PORTS=''; NAT_V6_MAP=''
    NODE_NAME='东京'; LOC_NAME='东京'; LOC_DONE=1; NODE_PREFIX='东京'; VPS_INIT_SKIP_GEO=1
}
# 交互式询问：用子 shell 函数体隔离 stub，避免污染后续断言里的真实 ask / save_state。
_t21_ask_pair() (
    ask() { case "$1" in
                'v4 节点域名') printf 'v4.example.com';;
                'v6 节点域名') printf 'v6.example.com';;
                *) printf '%s' "$2";; esac; }
    save_state() { :; }
    stdin_is_tty() { return 0; }
    ASSUME_YES=''; MODULES_ARG=''; MANAGE_ONLY=0
    CLIENT_DOMAIN=''; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''; CLIENT_DOMAIN_FORCE_IP=1
    ask_client_domains >/dev/null 2>&1
    printf '%s/%s/%s' "$CLIENT_DOMAIN_V4" "$CLIENT_DOMAIN_V6" "$CLIENT_DOMAIN_FORCE_IP"
)
_t21_ask_clear() (
    ask() { printf -- '-'; }
    save_state() { :; }
    stdin_is_tty() { return 0; }
    ASSUME_YES=''; MODULES_ARG=''; MANAGE_ONLY=0
    CLIENT_DOMAIN='shared.example.com'
    CLIENT_DOMAIN_V4='v4.example.com'; CLIENT_DOMAIN_V6='v6.example.com'
    ask_client_domains >/dev/null 2>&1
    printf '%s/%s/%s' "$CLIENT_DOMAIN" "$CLIENT_DOMAIN_V4" "$CLIENT_DOMAIN_V6"
)
_t21_ask_noask() (
    ask() { printf 'called.example.com'; }
    save_state() { :; }
    ASSUME_YES=1; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''
    ask_client_domains >/dev/null 2>&1
    _a="${CLIENT_DOMAIN_V4:-}-${CLIENT_DOMAIN_V6:-}"
    ASSUME_YES=''; MODULES_ARG='8'; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''
    ask_client_domains >/dev/null 2>&1
    _b="${CLIENT_DOMAIN_V4:-}-${CLIENT_DOMAIN_V6:-}"
    MODULES_ARG=''; stdin_is_tty() { return 1; }; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''
    ask_client_domains >/dev/null 2>&1
    _c="${CLIENT_DOMAIN_V4:-}-${CLIENT_DOMAIN_V6:-}"
    printf '%s:%s:%s' "$_a" "$_b" "$_c"
)
chk "交互式向导按 v4 / v6 分别询问客户端域名" 'v4.example.com/v6.example.com/0' "$(_t21_ask_pair)"
chk "交互式两族都清空时共用域名一并清掉" '//' "$(_t21_ask_clear)"
chk "交互式在 --yes / --modules / 非 TTY 下不问域名" '-:-:-' "$(_t21_ask_noask)"
chk "交互式询问函数已挂到主流程" '1' \
    "$( declare -f main | grep -qF 'ask_client_domains' && echo 1 || echo 0 )"
chk "json_vless_out 的 server 是域名而不是 IP" '1' \
    "$( _t21_env; _o="$(json_vless_out '1.2.3.4' '东京 v4-vl')"; \
        [[ $_o == *'"server": "node.example.com"'* && $_o != *'"server": "1.2.3.4"'* ]] && echo 1 || echo 0 )"
chk "json_hy2_out 的 server 是域名而不是 IP" '1' \
    "$( _t21_env; _o="$(json_hy2_out '2001:db8::1' '东京 v6-hy2')"; \
        [[ $_o == *'"server": "node.example.com"'* && $_o != *'"server": "[2001:db8::1]"'* ]] && echo 1 || echo 0 )"
chk "vless 分享链接用域名且不带方括号" '1' \
    "$( _t21_env; T_VL=('东京 v4-vl' '东京 v6-vl'); T_HY2=(); _l="$(vless_link_for 1)"; \
        [[ $_l == *'@node.example.com:443?'* && $_l != *'2001:db8::1'* && $_l != *'[node.example.com]'* ]] && echo 1 || echo 0 )"
chk "hy2 分享链接用域名且不带方括号" '1' \
    "$( _t21_env; T_HY2=('东京 v4-hy2' '东京 v6-hy2'); T_VL=(); _l="$(hy2_link_for 1)"; \
        [[ $_l == *'@node.example.com:16407/'* && $_l != *'2001:db8::1'* ]] && echo 1 || echo 0 )"
chk "v6 专属域名只改 v6 节点的 server" '1' \
    "$( _t21_env; CLIENT_DOMAIN_V6='v6.example.com'; \
        _a="$(json_vless_out '1.2.3.4' 't4')"; _b="$(json_vless_out '2001:db8::1' 't6')"; \
        [[ $_a == *'"server": "node.example.com"'* && $_b == *'"server": "v6.example.com"'* ]] && echo 1 || echo 0 )"
chk "v4 专属域名只改 v4 节点的 server" '1' \
    "$( _t21_env; CLIENT_DOMAIN_V4='v4.example.com'; \
        _a="$(json_vless_out '1.2.3.4' 't4')"; _b="$(json_vless_out '2001:db8::1' 't6')"; \
        [[ $_a == *'"server": "v4.example.com"'* && $_b == *'"server": "node.example.com"'* ]] && echo 1 || echo 0 )"
chk "v4 / v6 各给独立域名时两族 server 完全分开" '1' \
    "$( _t21_env; CLIENT_DOMAIN=''; CLIENT_DOMAIN_V4='v4.example.com'; CLIENT_DOMAIN_V6='v6.example.com'; \
        _a="$(json_vless_out '1.2.3.4' 't4')"; _b="$(json_hy2_out '2001:db8::1' 't6')"; \
        [[ $_a == *'"server": "v4.example.com"'* && $_b == *'"server": "v6.example.com"'* \
           && $_a != *'v6.example.com'* && $_b != *'v4.example.com'* ]] && echo 1 || echo 0 )"
chk "分族域名优先于共用域名" 'v4.example.com/v6.example.com' \
    "$( _t21_env; CLIENT_DOMAIN_V4='v4.example.com'; CLIENT_DOMAIN_V6='v6.example.com'; \
        printf '%s/%s' "$(client_host_for '1.2.3.4')" "$(client_host_for '2001:db8::1')" )"
chk "分族域名模式下分享链接也按族分开" '1' \
    "$( _t21_env; CLIENT_DOMAIN_V4='v4.example.com'; CLIENT_DOMAIN_V6='v6.example.com'; \
        T_VL=('东京 v4-vl' '东京 v6-vl'); T_HY2=(); \
        _a="$(vless_link_for 0)"; _b="$(vless_link_for 1)"; \
        [[ $_a == *'@v4.example.com:'* && $_b == *'@v6.example.com:'* ]] && echo 1 || echo 0 )"
chk "client_domain_report 分开时输出两行且标注已分开" '1' \
    "$( _t21_env; CLIENT_DOMAIN=''; CLIENT_DOMAIN_V4='v4.example.com'; CLIENT_DOMAIN_V6='v6.example.com'; \
        _r="$(client_domain_report status)"; \
        [[ $_r == *'v4.example.com'* && $_r == *'v6.example.com'* && $_r == *'已分开'* ]] && echo 1 || echo 0 )"
chk "client_domain_report 共用时提示可分开" '1' \
    "$( _t21_env; _r="$(client_domain_report status)"; \
        [[ $_r == *'两族共用'* && $_r == *'--client-domain-v4'* ]] && echo 1 || echo 0 )"
chk "--no-client-domain 仍能回到裸 IP（旧行为）" '1' \
    "$( _t21_env; CLIENT_DOMAIN=''; DOMAIN='fallback.example.com'; CLIENT_DOMAIN_FORCE_IP=1; \
        _o="$(json_vless_out '1.2.3.4' 't4')"; [[ $_o == *'"server": "1.2.3.4"'* ]] && echo 1 || echo 0 )"
chk "link_host 给 IPv6 加方括号、给域名不加" '[2001:db8::1]/node.example.com' \
    "$( printf '%s/%s' "$(link_host '2001:db8::1')" "$(link_host 'node.example.com')" )"
chk "render_client_outbounds 全量节点的 server 都是域名" '1' \
    "$( _t21_env; _j="$(render_client_outbounds)"; \
        [[ $_j == *'"server": "node.example.com"'* && $_j != *'"server": "1.2.3.4"'* \
           && $_j != *'"server": "2001:db8::1"'* ]] && echo 1 || echo 0 )"
chk "域名模式下 NAT 分族端口仍按真实 IP 取" '30443/443' \
    "$( _t21_env; NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=1; \
        parse_nat_map 'ssh=20017,vless=30443' >/dev/null 2>&1; \
        printf '%s/%s' "$(client_port_for vless '1.2.3.4')" "$(client_port_for vless '2001:db8::1')" )"
chk "四个域名键在 keep 模式被提示忽略" '1' \
    "$( declare -f warn_rerun_params_ignored | grep -qF 'CLIENT_DOMAIN_V4' && \
        declare -f warn_rerun_params_ignored | grep -qF 'CLIENT_DOMAIN_FORCE_IP' && echo 1 || echo 0 )"
chk "show_status 走分族域名报告" '1' \
    "$( declare -f show_status | grep -qF 'client_domain_report status' && echo 1 || echo 0 )"
chk "四个域名键都持久化并被 load_state 读回" 'node.example.com/v4.example.com/v6.example.com/0' \
    "$( _t21_env; CLIENT_DOMAIN_V4='v4.example.com'; CLIENT_DOMAIN_V6='v6.example.com'; \
        STATE_DIR="$SELF/state-domain-v4"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; declare -A CLI_SET=(); save_state; \
        CLIENT_DOMAIN=''; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''; CLIENT_DOMAIN_FORCE_IP=1; load_state; \
        _r="$(printf '%s/%s/%s/%s' "$CLIENT_DOMAIN" "$CLIENT_DOMAIN_V4" "$CLIENT_DOMAIN_V6" "$CLIENT_DOMAIN_FORCE_IP")"; \
        rm -rf "$STATE_DIR"; printf '%s' "$_r" )"
chk "客户端域名写入 state.env 并被 load_state 读回" 'node.example.com/v6.example.com/0' \
    "$( _t21_env; CLIENT_DOMAIN_V6='v6.example.com'; \
        STATE_DIR="$SELF/state-domain"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; declare -A CLI_SET=(); save_state; \
        CLIENT_DOMAIN=''; CLIENT_DOMAIN_V6=''; CLIENT_DOMAIN_FORCE_IP=0; load_state; \
        _r="$(printf '%s/%s/%s' "$CLIENT_DOMAIN" "$CLIENT_DOMAIN_V6" "$CLIENT_DOMAIN_FORCE_IP")"; \
        rm -rf "$STATE_DIR"; printf '%s' "$_r" )"
chk "keep 模式按 state.env 恢复域名，不吃命令行新值" 'old.example.com' \
    "$( _t21_env; STATE_DIR="$SELF/state-domain-keep"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'CLIENT_DOMAIN="old.example.com"\nCLIENT_DOMAIN_FORCE_IP="0"\n' > "$STATE_FILE"; \
        RERUN_MODE=keep; CLIENT_DOMAIN='new.example.com'; declare -A CLI_SET=([CLIENT_DOMAIN]=1); \
        restore_client_domain_for_keep >/dev/null 2>&1; _r="$CLIENT_DOMAIN"; \
        rm -rf "$STATE_DIR"; printf '%s' "$_r" )"
chk "keep 模式按 state.env 恢复 DOMAIN 等服务端参数" 'old.example.com/10s/30s' \
    "$( _t21_env; STATE_DIR="$SELF/state-srv-keep"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'DOMAIN="old.example.com"\nTCP_KEEP_ALIVE="10s"\nHOP_INTERVAL_MAX="30s"\n' > "$STATE_FILE"; \
        RERUN_MODE=keep; DOMAIN='new.example.com'; TCP_KEEP_ALIVE='5s'; HOP_INTERVAL_MAX='60s'; \
        declare -A CLI_SET=([DOMAIN]=1 [TCP_KEEP_ALIVE]=1 [HOP_INTERVAL_MAX]=1); \
        restore_server_params_for_keep >/dev/null 2>&1; \
        _r="$(printf '%s/%s/%s' "$DOMAIN" "$TCP_KEEP_ALIVE" "$HOP_INTERVAL_MAX")"; \
        rm -rf "$STATE_DIR"; RERUN_MODE=''; printf '%s' "$_r" )"
chk "keep 恢复函数会清掉对应 CLI_SET 标记" '0' \
    "$( _t21_env; STATE_DIR="$SELF/state-srv-keep2"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'DOMAIN="old.example.com"\n' > "$STATE_FILE"; \
        RERUN_MODE=keep; DOMAIN='new.example.com'; declare -A CLI_SET=([DOMAIN]=1); \
        restore_server_params_for_keep >/dev/null 2>&1; \
        _r="$( [[ -n ${CLI_SET[DOMAIN]:-} ]] && echo 1 || echo 0 )"; \
        rm -rf "$STATE_DIR"; RERUN_MODE=''; printf '%s' "$_r" )"
chk "非 keep 模式恢复函数不动 CLI 新值" 'new.example.com' \
    "$( _t21_env; STATE_DIR="$SELF/state-srv-keep3"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'DOMAIN="old.example.com"\n' > "$STATE_FILE"; \
        RERUN_MODE=new; DOMAIN='new.example.com'; declare -A CLI_SET=([DOMAIN]=1); \
        restore_server_params_for_keep >/dev/null 2>&1; _r="$DOMAIN"; \
        rm -rf "$STATE_DIR"; RERUN_MODE=''; printf '%s' "$_r" )"
chk "keep 恢复：state 缺键时保留 CLI 值（不清成空串）" '9000' \
    "$( _t21_env; STATE_DIR="$SELF/state-srv-keep4"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'DOMAIN="old.example.com"\n' > "$STATE_FILE"; \
        RERUN_MODE=keep; VLESS_PORT='9000'; declare -A CLI_SET=([VLESS_PORT]=1 [DOMAIN]=1); \
        restore_server_params_for_keep >/dev/null 2>&1; _r="$VLESS_PORT"; \
        rm -rf "$STATE_DIR"; RERUN_MODE=''; printf '%s' "$_r" )"
chk "keep 恢复：state 缺键时不清 CLI_SET 标记（不算已忽略）" '1' \
    "$( _t21_env; STATE_DIR="$SELF/state-srv-keep5"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'DOMAIN="old.example.com"\n' > "$STATE_FILE"; \
        RERUN_MODE=keep; VLESS_PORT='9000'; declare -A CLI_SET=([VLESS_PORT]=1); \
        restore_server_params_for_keep >/dev/null 2>&1; \
        _r="$( [[ -n ${CLI_SET[VLESS_PORT]:-} ]] && echo 1 || echo 0 )"; \
        rm -rf "$STATE_DIR"; RERUN_MODE=''; printf '%s' "$_r" )"
chk "keep 恢复链覆盖 HOP_RANGE（跳跃范围一并打回）" '30000:40000' \
    "$( _t21_env; STATE_DIR="$SELF/state-srv-keep6"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'HOP_RANGE="30000:40000"\n' > "$STATE_FILE"; \
        RERUN_MODE=keep; HOP_RANGE='31000:41000'; declare -A CLI_SET=([HOP_RANGE]=1); \
        restore_server_params_for_keep >/dev/null 2>&1; _r="$HOP_RANGE"; \
        rm -rf "$STATE_DIR"; RERUN_MODE=''; printf '%s' "$_r" )"
chk "warn_rerun_params_ignored 覆盖 DOMAIN / 保活 / 跳跃间隔键" '1' \
    "$( declare -f warn_rerun_params_ignored | grep -qF 'DOMAIN REALITY_SNI' && \
        declare -f warn_rerun_params_ignored | grep -qF 'TCP_KEEP_ALIVE' && \
        declare -f warn_rerun_params_ignored | grep -qF 'HOP_INTERVAL_MAX' && echo 1 || echo 0 )"
chk "NAT 键不在「被忽略」名单而在「不受恢复链约束」警示里" '1' \
    "$( _t21_env; RERUN_MODE=keep; declare -A CLI_SET=([NAT_PORTS]=1); \
        _out="$(warn_rerun_params_ignored 2>&1)"; RERUN_MODE=''; \
        [[ $_out == *'不受「沿用旧配置」恢复链约束'* && $_out == *'NAT_PORTS'* \
           && $_out != *'不会写入配置文件'* ]] && echo 1 || echo 0 )"
chk "NAT 键与普通键同给时两条告警齐发" '1' \
    "$( _t21_env; RERUN_MODE=keep; declare -A CLI_SET=([NAT_PORTS]=1 [CERT_CN]=1); \
        _out="$(warn_rerun_params_ignored 2>&1)"; RERUN_MODE=''; \
        [[ $_out == *'不会写入配置文件'* && $_out == *'CERT_CN'* \
           && $_out == *'不受「沿用旧配置」恢复链约束'* && $_out == *'NAT_PORTS'* ]] && echo 1 || echo 0 )"
chk "keep 下降级时明示 config.json 未同步（防三方错位）" '1' \
    "$( declare -f m_reality | grep -qF '重跑模块 8 后才会按新目标重写配置' && echo 1 || echo 0 )"
chk "SB_STATE_AHEAD 已持久化（跨进程分叉警示）" '1' \
    "$( [[ " ${STATE_KEYS[*]} " == *' SB_STATE_AHEAD '* ]] && \
        declare -f m_genconfig | grep -qF 'SB_STATE_AHEAD=0' && echo 1 || echo 0 )"
chk "写路径有实例互斥锁（flock）" '1' \
    "$( declare -f acquire_instance_lock | grep -qF 'flock' && \
        declare -f main | grep -qF 'acquire_instance_lock' && echo 1 || echo 0 )"
chk "doctor_port_check 不用 grep -q（防 SIGPIPE 假阴性）" '1' \
    "$( declare -f doctor_port_check | grep -qF 'grep -q' && echo 0 || echo 1 )"
chk "ask_client_domain 用 is_hostname 挡非法字符" '1' \
    "$( declare -f ask_client_domain | grep -qF 'is_hostname' && echo 1 || echo 0 )"
chk "--no-client-domain 的 FORCE_IP 也持久化" '1' \
    "$( _t21_env; CLIENT_DOMAIN=''; CLIENT_DOMAIN_V6=''; CLIENT_DOMAIN_FORCE_IP=1; \
        STATE_DIR="$SELF/state-domain"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; declare -A CLI_SET=(); save_state; \
        CLIENT_DOMAIN_FORCE_IP=0; load_state; _r="$CLIENT_DOMAIN_FORCE_IP"; \
        rm -rf "$STATE_DIR"; printf '%s' "$_r" )"

# ---- T22 --rotate-secrets 定向轮换（纯函数） ----
chk "rotate 清空四项会话凭据" '4' \
    "$( UUID='u1'; SHORT_ID='s1'; HY2_PW='h1'; OBFS_PW='o1'; rotate_session_credentials; \
        printf '%s' "$( [[ -z $UUID && -z $SHORT_ID && -z $HY2_PW && -z $OBFS_PW ]] && echo 4 || echo 0 )" )"
chk "rotate 标记 CRED_ROTATED=1" '1' \
    "$( UUID='u1'; rotate_session_credentials; printf '%s' "$CRED_ROTATED" )"
chk "rotate 后 Reality 密钥保持不变" 'kept' \
    "$( REALITY_PRIV='kp'; rotate_session_credentials; printf '%s' "$( [[ $REALITY_PRIV == kp ]] && echo kept || echo lost )" )"
chk "rotate 空凭据时不误报轮换" '0' \
    "$( UUID=''; SHORT_ID=''; HY2_PW=''; OBFS_PW=''; rotate_session_credentials; printf '%s' "$CRED_ROTATED" )"

# ---- T23 --uninstall：Caddyfile 归属判定（决定回落站是否拆除） ----
# 用套件沙箱内的相对路径：Windows 上 mktemp 返回带反斜杠的路径会干扰 grep 匹配，
# 且目标平台 Debian 上 SB_DIR 恒为 /etc/sing-box 这样的 POSIX 路径。
_t23="$SELF/state-caddy"
rm -rf "$_t23"; mkdir -p "$_t23/cert"
chk "Caddyfile 不存在判为非脚本部署" '0' \
    "$( SB_DIR="$_t23"; caddyfile_is_ours "$_t23/none.conf" && echo 1 || echo 0 )"
chk "非脚本 Caddyfile（无 SB_DIR 证书引用）不拆" '0' \
    "$( SB_DIR="$_t23"; printf 'example.com {\n  file_server\n}\n' > "$_t23/user.conf"; \
        caddyfile_is_ours "$_t23/user.conf" && echo 1 || echo 0 )"
chk "引用 SB_DIR 证书的 Caddyfile 判为脚本部署" '1' \
    "$( SB_DIR="$_t23"; printf 'd:8443 {\n  tls %s/cert/fullchain.cer %s/cert/private.key\n}\n' "$_t23" "$_t23" > "$_t23/ours.conf"; \
        caddyfile_is_ours "$_t23/ours.conf" && echo 1 || echo 0 )"
chk "判定不匹配其他路径的证书引用" '0' \
    "$( SB_DIR="$_t23/other"; printf 'tls /etc/ssl/cert.pem\n' > "$_t23/foreign.conf"; \
        caddyfile_is_ours "$_t23/foreign.conf" && echo 1 || echo 0 )"
rm -rf "$_t23"

# ---- T24 端口/数值进制与清单边界（bash 算术会把 0443 当八进制 291） ----
chk "is_port 接受 1" '1' "$(is_port 1 && echo 1 || echo 0)"
chk "is_port 接受 443" '1' "$(is_port 443 && echo 1 || echo 0)"
chk "is_port 接受边界 65535" '1' "$(is_port 65535 && echo 1 || echo 0)"
chk "is_port 拒绝 0" '0' "$(is_port 0 && echo 1 || echo 0)"
chk "is_port 拒绝前导零 0443" '0' "$(is_port 0443 && echo 1 || echo 0)"
chk "is_port 拒绝越界 65536" '0' "$(is_port 65536 && echo 1 || echo 0)"
chk "need_posint 拒绝前导零 050" '1' "$( ( need_posint --up-mbps 050 ) >/dev/null 2>&1 && echo 0 || echo 1 )"
chk "need_posint 接受 50" '1' "$( need_posint --up-mbps 50 >/dev/null 2>&1 && echo 1 || echo 0 )"
chk "显式空清单不回退 v4 清单（约定：空清单直接判为包含）" '1' \
    "$( NAT_PORTS='30022,30443'; nat_ports_contains 30445 "" && echo 1 || echo 0 )"
chk "nat_ports_contains 缺省第二参数仍用 NAT_PORTS" '1' \
    "$( NAT_PORTS='30022,30443'; nat_ports_contains 30443 && echo 1 || echo 0 )"
chk "mark_cli --client-domain 不把分族域名记成命令行指定" '0' \
    "$( declare -A CLI_SET=(); mark_cli --client-domain; \
        [[ -z ${CLI_SET[CLIENT_DOMAIN_V4]:-} && -z ${CLI_SET[CLIENT_DOMAIN_V6]:-} ]] && echo 0 || echo 1 )"
chk "mark_cli --no-client-domain 仍标记三个域名键" '1' \
    "$( declare -A CLI_SET=(); mark_cli --no-client-domain; \
        [[ -n ${CLI_SET[CLIENT_DOMAIN]:-} && -n ${CLI_SET[CLIENT_DOMAIN_V4]:-} && -n ${CLI_SET[CLIENT_DOMAIN_V6]:-} ]] && echo 1 || echo 0 )"

# ---- T25 静态 lint：续行中间夹注释 ----
# 真实踩过的坑：printf 的续行里插了一行 `# 说明`，注释会就地结束整条命令，
# 后面的实参变成一个独立命令被执行（shaper 写成 1000mbit 时就是
# "1000mbit: command not found" → 退出码 127 → 模块 9 整段中止）。
# 这种错误 bash -n 查不出来，只能靠文本扫描兜住。
_SRC="$SELF/../vps-init.sh"
chk "脚本里没有夹在续行中间的注释行" '0' \
    "$( awk 'prev ~ /\\[ \t]*$/ && $0 ~ /^[ \t]*#/ {n++} {prev=$0} END{print n+0}' "$_SRC" )"
# 端口校验只能有一个入口（is_port）。内联 `[[ $X =~ ^[0-9]+$ ]] + 算术比较` 会放过
# 前导零（0443），而 bash 算术把它当八进制 291，校验值与实际写入值就对不上。
chk "SSH 端口校验统一走 is_port（无内联数字正则）" '0' \
    "$(grep -c 'SSH_PORT =~ \^\[0-9\]' "$_SRC" || true)"

# ---- T26 Round N：帮助文本对齐 / SSH 放行复核 / caddy 源形状校验 / doctor v6 nat 能力 ----
# -y 短选项一直在 cmd_parse 里支持（--yes|-y），但帮助与文档都没写 —— 文档与实现不一致。
chk "usage 列出 -y 短选项（与 cmd_parse 一致）" '1' \
    "$( awk '/usage\(\)/,/^}/' "$_SRC" | grep -c -- '--yes, -y' )"
# --acme-ca 实际接受 letsencrypt_test/zerossl/buypass/google/sslcom 及 http(s) 地址
# （校验分支 1178 行写明了），帮助只写「可选 zerossl」会让用户以为别的都非法。
chk "usage --acme-ca 写明 http(s) 地址写法" '1' \
    "$( awk '/usage\(\)/,/^}/' "$_SRC" | grep -c 'acme.sh --server' )"
# RERUN_MODE 环境变量写法 overview.md 参数表有、帮助没有，帮助补齐对齐。
chk "usage --config-mode 提及 RERUN_MODE 环境变量" '1' \
    "$( awk '/usage\(\)/,/^}/' "$_SRC" | grep -c 'RERUN_MODE=keep|new' )"
# SSH 放行规则插入后必须复核：插入失败被 || true 吞掉而默认策略 DROP 时会锁死登录。
chk "m_ssh 插入 SSH 放行规则后有复核与告警" '1' \
    "$( declare -f m_ssh | grep -c 'SSH 放行规则未生效' )"
chk "m_ssh 不再裸吞 iptables -I 失败（旧写法 -I ... || true 已移除）" '0' \
    "$( declare -f m_ssh | grep -c '\-I INPUT 1 -p tcp --dport "\$p" -j ACCEPT || true' )"
# caddy apt 源内容形状校验：CDN 故障页写进 keyring/sources.list.d 会污染后续 apt 操作。
chk "m_reality 校验 caddy 公钥形状（BEGIN PGP PUBLIC KEY BLOCK）" '1' \
    "$( declare -f m_reality | grep -c 'BEGIN PGP PUBLIC KEY BLOCK' )"
chk "m_reality 校验 caddy 源含 deb 行" '1' \
    "$( declare -f m_reality | grep -cE "grep -qE .*deb " )"
chk "caddy 安装失败时回滚 apt 源与公钥" '1' \
    "$( declare -f m_reality | grep -c '回滚新增的 apt 源与公钥' )"
# doctor v6 跳跃 DNAT 检查以 nat 表查询成功为准：ip6tables 存在但内核无 ip6table_nat
# 时查询失败，不应把 v6 DNAT 报成「缺失」。
chk "cmd_doctor 用 _nat6_ok 门控 v6 跳跃 DNAT 检查" '1' \
    "$( declare -f cmd_doctor | grep -c '\[\[ \$_nat6_ok -eq 1 \]\] && _doct_hop_v6=1' )"
chk "cmd_doctor 不再仅凭 ip6tables 命令存在就要求 v6 DNAT" '0' \
    "$( declare -f cmd_doctor | grep -c 'command -v ip6tables >/dev/null 2>&1 && _doct_hop_v6=1' )"
chk "cmd_doctor 捕获 _nat6 查询成功标志" '1' \
    "$( declare -f cmd_doctor | grep -c '_nat6_ok=1' )"

# ---- T27 Round O：裸 -- 防崩 / apt 显式守卫 / pre-commit 单遍 / 轮换文案 ----
# 裸 -- 是选项结束符：mark_cli 的 --*) 分支会把 `${opt#--}` 变成空串，
# CLI_SET[""]=1 在 bash 里是 bad array subscript（脚本直接崩）。
chk "mark_cli 对裸 -- 不产生空下标" '0' \
    "$( declare -A CLI_SET=(); mark_cli -- 2>/dev/null; [[ ${#CLI_SET[@]} -eq 0 ]] && echo 0 || echo 1 )"
chk "裸 -- 被吞掉且后续选项照常生效" '0' \
    "$( bash "$SELF/../vps-init.sh" -- --help >/dev/null 2>&1; echo $? )"
chk "apt-get update 有显式 die 守卫（条件上下文吞 errexit）" '1' \
    "$( declare -f apt_update | grep -c 'apt-get update -qq || die' )"
# pre-commit 钩子曾跑两遍全量回归（第二遍只为 grep「层跳过」），单遍即可
chk "pre-commit 只调用一次 all.sh" '1' \
    "$( grep -c 'bash \.selftest/all\.sh' "$SELF/../.githooks/pre-commit" )"
# --rotate-secrets 不动 Reality 密钥与自签证书，摘要文案不得写成「重新生成全套」
chk "轮换模式有专属凭据文案（Reality 密钥/证书不变）" '1' \
    "$( grep -c 'info "--rotate-secrets：只轮换各协议会话凭据' "$SELF/../vps-init.sh" )"

# ---- T28 Round O 补丁：形状校验清缓存副本 / NAT 分支 v6 门控 / 回滚只删新建文件 ----
# 校验失败只删目标文件不够：fetch_file 还把内容存进了 fetch_cache_path 副本，
# 重跑先命中坏缓存 → 校验再失败 → 死循环卡死在同一步。
chk "caddy 公钥形状校验失败同时清理缓存副本" '1' \
    "$( declare -f m_reality | grep -c "fetch_cache_path 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key'" )"
chk "caddy 源形状校验失败同时清理缓存副本" '1' \
    "$( declare -f m_reality | grep -c "fetch_cache_path 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt'" )"
# NAT_ACTIVE 分支此前漏了 _nat6_ok 门控（Round N 只改了非 NAT 分支）
chk "doctor NAT 分支的 v6 DNAT 检查也用 _nat6_ok 门控" '1' \
    "$( declare -f cmd_doctor | grep -c 'NAT_V6_OPEN:-0} -eq 1 && \$_nat6_ok -eq 1' )"
# 回滚只删本次新建的文件，不误删用户手工预建的同名 keyring / 源
chk "caddy 回滚只删本次新建的文件（有存在性标记）" '1' \
    "$( declare -f m_reality | grep -c '_caddy_repo_new -eq 1' )"

# ---- T29 Round P 补丁：urlenc 非 ASCII / cert 大小写 / 形态校验 / 回落诚实文案 / keep 文案 / source 安全 ----
echo "=========== T29 Round P 补丁 ==========="
# 默认中文节点名会进分享链接 fragment：非 ASCII 必须按 UTF-8 字节百分号编码，
# 否则链接裸奔 UTF-8 字节，部分客户端解析 fragment 会乱码/截断
chk "urlenc 非 ASCII 按 UTF-8 逐字节百分号编码" '%E4%B8%AD%E6%96%87' "$(urlenc '中文')"
chk "urlenc 混合 ASCII/非 ASCII" 'a%E4%B8%ADb%20c' "$(urlenc 'a中b c')"
# DNS 不分大小写：证书 CN/SAN 与域名比对必须双侧小写归一，否则大写 CN 会被误判不匹配
if command -v openssl >/dev/null 2>&1; then
    _t29="$(mktemp -d 2>/dev/null || true)"
    if [[ -n $_t29 ]] && openssl req -x509 -newkey rsa:2048 -nodes \
            -keyout "${_t29}/k.pem" -out "${_t29}/c.pem" \
            -subj '/CN=Node1.Example.COM' -days 1 \
            -addext 'subjectAltName=DNS:Node1.Example.COM' >/dev/null 2>&1; then
        chk "证书 CN 大写、域名小写仍匹配" '0' \
            "$(cert_domain_matches "${_t29}/c.pem" node1.example.com && echo 0 || echo 1)"
        chk "证书域名大写查询仍匹配" '0' \
            "$(cert_domain_matches "${_t29}/c.pem" NODE1.EXAMPLE.COM && echo 0 || echo 1)"
    else
        echo "SKIP  本机 openssl 无法生成临时证书，跳过证书大小写用例"
    fi
    [[ -n $_t29 ]] && rm -rf "$_t29" 2>/dev/null || true
else
    echo "SKIP  无 openssl，跳过证书大小写用例"
fi
# 下载形态校验：CDN 错误页（HTML）混进 install.sh 直接 sh 执行只留一行难懂语法错
chk "m_singbox 执行 install.sh 前拒收 HTML 形态" '1' \
    "$( declare -f m_singbox | grep -c 'head -c 1 "$inst"' )"
chk "m_singbox 形态校验失败同步清缓存副本" '1' \
    "$( declare -f m_singbox | grep -c "fetch_cache_path 'https://sing-box.app/install.sh'" )"
chk "m_reality 执行 acme install 前拒收 HTML 形态" '1' \
    "$( declare -f m_reality | grep -c 'head -c 1 "$acme_inst"' )"
chk "m_reality acme 形态校验失败同步清缓存副本" '1' \
    "$( declare -f m_reality | grep -c "fetch_cache_path 'https://get.acme.sh'" )"
# --web-page 指定文件缺失时必须告警，不能静默退内置页（用户以为自定义页已生效）
chk "web-page 缺失时告警而非静默换内置页" '1' \
    "$( declare -f m_reality | grep -c '已改用内置页面' )"
# 回落自检失败不得谎报「已就绪」
chk "回落自检失败文案如实改口" '1' \
    "$( declare -f m_reality | grep -c '已配置但自检未通过' )"
# Caddyfile 原子写：先写 .new、fmt+validate 通过再替换，中断不留半截配置
chk "Caddyfile 先写 .new 再原子替换" '1' \
    "$( declare -f m_reality | grep -c 'mv -f /etc/caddy/Caddyfile.new' )"
# keep 承诺精确到 sing-box：模块 7 仍会维护 Caddyfile / 重启 caddy，不得笼统写「不重启服务」
chk "keep 文案精确到「不重启 sing-box」" '4' \
    "$( grep -c '不重启 sing-box' "$SELF/../vps-init.sh" )"
chk "keep 文案不再笼统写「不重启服务」" '0' \
    "$( grep -c '不重启服务' "$SELF/../vps-init.sh" )"
# hop_interval_max 需 ≥1.14（严格未知字段检查会整份拒收客户端 JSON），版本注记必须写明
chk "客户端版本注记写明 hop_interval_max 版本要求" '1' \
    "$( grep -c 'hop_interval_max 字段需' "$SELF/../vps-init.sh" )"
# 被 source 载入时不得吃掉调用方位置参数（shift 会毁调用方 $@、未知参数分支会 exit 调用方）
chk "source 载入不消耗调用方位置参数" '2' \
    "$( bash -c 'set -- a b; source "$1" >/dev/null 2>&1; echo $#' _ "$SELF/../vps-init.sh" )"
# 解析抽成 parse_cli_args：探针（verify.sh）source 后显式调用，语义与直接执行一致
chk "parse_cli_args 显式调用可解析命令行" '1234' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; parse_cli_args --ssh-port 1234 >/dev/null 2>&1; echo $SSH_PORT' _ "$SELF/../vps-init.sh" )"

echo "=========== T30 Round Q 补丁（失败分支可达性 / 文档一致性） ==========="
# 失败处置分支必须真正可达：systemctl 重启失败若被 errexit 提前退出，回滚/指引就成了死代码
chk "m_ssh 重启失败交给 is-active 回滚（不裸调）" '2' \
    "$( declare -f m_ssh | grep -c 'restart ssh.socket || true\|restart sshd || true' )"
chk "m_genconfig enable/restart 失败交给 is-active 指引" '2' \
    "$( declare -f m_genconfig | grep -c 'enable --now sing-box > /dev/null 2>&1\|restart sing-box || true' )"
# --status 只读视图不得因 state.env 缺键被 pipefail 打死
chk "--status 展示管道无未守卫的 STATE_FILE grep" '0' \
    "$( grep -F '"$STATE_FILE" 2>/dev/null | sed' "$SELF/../vps-init.sh" | grep -vc '|| true' )"
# doctor 取不到指纹时明确 warn，不再落进 else 谎报「一致」
chk "doctor 指纹取不到时降级为 warn" '1' \
    "$( grep -c '跳过 pinSHA256 比对' "$SELF/../vps-init.sh" )"
# CF Token 签发用完即清，不残留环境变量传给后续子进程
chk "CF_Token 签发后 unset" '1' \
    "$( grep -c 'unset CF_Token' "$SELF/../vps-init.sh" )"
# 文档一致性：--ips 探测条件、--doctor 清单、curl|bash 不再承诺「自动跳过」
chk "--ips 帮助写明「只有私网地址」触发探测" '1' \
    "$( grep -c '只有私网地址（NAT 机型）时' "$SELF/../vps-init.sh" )"
chk "--doctor 帮助含「状态与凭据」" '1' \
    "$( grep -c '状态与凭据 / 服务' "$SELF/../vps-init.sh" )"
chk "文档不再承诺 curl|bash 自动跳过向导" '0' \
    "$( cat "$SELF/../README.md" "$SELF/../overview.md" | grep -c '自动跳过' )"

echo "=========== T31 Round R 补丁（旅程/状态机/技术债） ==========="
# 卸载保留的 state（MANAGE_ONLY=1、无 config.json）不是「有旧配置可沿用」：
# 否则 keep 跳过模块 6、模块 8 再 die「请先执行模块 6」，形成走不通的死循环
chk "已卸载状态（MANAGE_ONLY=1）不算旧部署" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; SB_CONF=/nonexistent-config; UUID=abc
STATE_FILE=$(mktemp); printf "MANAGE_ONLY=\"1\"\nUUID=\"abc\"\n" > "$STATE_FILE"
has_existing_deployment && echo 0 || echo 1; rm -f "$STATE_FILE"' _ "$SELF/../vps-init.sh" )"
# 首次部署中途崩溃（state 有凭据、无 MANAGE_ONLY）仍必须有表态才允许覆盖
chk "部署中途状态仍算旧痕迹" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; SB_CONF=/nonexistent-config; UUID=abc
STATE_FILE=$(mktemp); printf "MANAGE_ONLY=\"0\"\nUUID=\"abc\"\n" > "$STATE_FILE"
has_existing_deployment && echo 1 || echo 0; rm -f "$STATE_FILE"' _ "$SELF/../vps-init.sh" )"
# --modules 全部无效必须硬失败：静默退出 0 会让自动化把「没执行」当成功
chk "--modules 全部无效时硬失败（不再静默退出 0）" '1' \
    "$( declare -f main | grep -qF '_sel_ok == 0' && echo 1 || echo 0 )"
# --rotate-secrets 不得在参数分支提前覆盖 MODULES_ARG（否则 --modules 在前的告警恒不触发）
chk "--rotate-secrets 不在解析分支覆盖模块清单" '0' \
    "$( declare -f parse_cli_args | grep -c 'ROTATE_SECRETS=1; MODULES_ARG' )"
# caddy 重启失败交给回落自检（_fb_ok）统一裁决，不能被 errexit 抢先退出
chk "caddy restart 失败交给自检裁决" '1' \
    "$( declare -f m_reality | grep -c 'systemctl restart caddy || true' )"
# 死代码清理：ipt_add 已被 ipt_head / ipt_add_nat 取代（自检会验 ipt_head 幂等）
chk "无调用方的 ipt_add 已删除" '0' \
    "$( grep -c '^ipt_add()' "$SELF/../vps-init.sh" || true )"
# 卸载只在回落站确为本脚本部署时删 80 放行（用户自建站点可能同样用 80）
chk "卸载 80 放行按回落站归属条件化" '3' \
    "$( declare -f cmd_uninstall | grep -c '_caddy_ours' )"
# 交付文件被删时 keep 不再假装「保持原样」
chk "keep 下交付文件缺失会明确告警" '1' \
    "$( grep -c '交付文件缺失' "$SELF/../vps-init.sh" )"
# 模块 1 的时区也要落盘（只跑 --modules 1 后重跑不应退回 UTC），且只改这一行
chk "m_base 用单行持久化保存时区" '1' \
    "$( declare -f m_base | grep -c 'save_state_key TZ_NAME' )"
# --bind-all 在 keep 下不生效，必须进「被忽略」名单
chk "BIND_ALL 在 keep 忽略名单内" '1' \
    "$( declare -f warn_rerun_params_ignored | grep -c 'BIND_ALL' )"

echo "=========== T32 is_host 拒绝「主机:端口」 ==========="
# handshake.server 只能是主机名/IP；带端口会被 sing-box 当域名解析，握手必失败
chk "is_host 拒绝 a.com:443" '0' "$( is_host a.com:443 && echo 1 || echo 0 )"
chk "is_host 拒绝 1.2.3.4:443" '0' "$( is_host 1.2.3.4:443 && echo 1 || echo 0 )"
chk "is_host 放行裸 IPv6" '1' "$( is_host 2001:db8::1 && echo 1 || echo 0 )"
chk "is_host 放行域名与 IPv4" '2' \
    "$( { is_host a.com && echo 1; is_host 1.2.3.4 && echo 1; } | wc -l | tr -d ' ' )"

echo "=========== T33 Round S 补丁（单行持久化 / 卸载优先 / 指引可达） ==========="
# save_state_key 只能改目标行：全量 save_state 会把未还原的 CLI 参数写进部署记录
chk "save_state_key 不覆盖其他键" 'ok' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; d=$(mktemp -d); STATE_FILE="$d/s.env"
printf "DOMAIN=\"old\"\nTZ_NAME=\"x\"\nUUID=\"keep\"\n" > "$STATE_FILE"
TZ_NAME=y; save_state_key TZ_NAME
grep -q "^DOMAIN=\"old\"$" "$STATE_FILE" && grep -q "^UUID=\"keep\"$" "$STATE_FILE" \
  && grep -q "^TZ_NAME=\"y\"$" "$STATE_FILE" && echo ok; rm -f "$STATE_FILE"' _ "$SELF/../vps-init.sh" )"
# --uninstall 优先：同时给 --rotate-secrets --keep-config 也不能 die 掉合法卸载
chk "--uninstall 下 rotate+keep 不再 die（卸载优先）" '0' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; parse_cli_args --uninstall --rotate-secrets --keep-config --yes >/dev/null 2>&1; echo $?' _ "$SELF/../vps-init.sh" )"
# keep 下模块 9 的补写指引必须带 --new-config（keep 会提前 return，不会写文件）
chk "模块 9 补写指引带 --new-config" '2' \
    "$( grep -c 'modules 9 --new-config' "$SELF/../vps-init.sh" )"
# BIND_ALL 与恢复链对齐（keep 下 CLI 值会被 state 打回，才配叫「被忽略」）
chk "BIND_ALL 在 keep 恢复链内" '1' \
    "$( declare -f restore_server_params_for_keep | grep -c 'BIND_ALL' )"

echo "=========== T34 实例锁不得吞掉 stderr ==========="
# 回归点：exec 9>>lock 2>/dev/null 会把整个 shell 的 stderr 永久重定向到 /dev/null，
# 之后 warn/err/die 全部静默（真机 Linux 才触发，Windows 无 flock 时被掩盖）
chk "acquire_instance_lock 后 stderr 仍可用" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1
STATE_DIR=$(mktemp -d); flock() { return 0; }
acquire_instance_lock
warn "stderr-alive" 2>&1' _ "$SELF/../vps-init.sh" | grep -c 'stderr-alive' )"
chk "锁文件重定向被分组包裹（不污染全局 stderr）" '1' \
    "$( grep -cF 'if ! { exec 9>>' "$SELF/../vps-init.sh" )"

echo "=========== T35 中断安全 / 防锁死 / 卸载据实 ==========="
# 信号处理：Ctrl-C / SSH 断开 / SIGTERM 必须清理 .tmp/.new 并给出可继续的提示
chk "写路径注册 INT/TERM/HUP 与 EXIT 清理" '8' \
    "$( declare -f main | grep -c "trap 'vpsinit_on_signal\|trap vpsinit_cleanup_tmps EXIT" )"
chk "登记的临时文件会被清理" 'CLEANED' \
    "$( bash -c 'source "$1" >/dev/null 2>&1
t="./.tmp-t35-$$"; : > "$t"; vpsinit_register_tmp "$t"; vpsinit_cleanup_tmps
[[ -e $t ]] && echo LEAK || echo CLEANED; rm -f "$t"' _ "$SELF/../vps-init.sh" )"
chk "中断时给出「可重跑继续」提示" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; vpsinit_on_signal TERM' _ "$SELF/../vps-init.sh" 2>&1 \
        | grep -c '重跑同一命令即可继续' )"
# 置 DROP 前必须确认「已建立/关联连接放行」规则存在，否则现有 SSH 会话当场被切断
chk "DROP 前校验已建立连接放行规则" '1' \
    "$( declare -f m_firewall | grep -c '已建立/关联连接放行' )"
# NAT 向导：SSH 外部端口不在清单里必须让用户确认，不能默默继续（否则改端口后锁死）
chk "向导在 SSH 端口缺失时要求确认" '1' \
    "$( grep -c '不含 SSH 外部端口' "$SELF/../vps-init.sh" )"
# keep 早退：配置比进程新时必须提示进程仍加载旧配置
chk "keep 早退检测配置比进程新" '1' \
    "$( declare -f m_genconfig | grep -c '比 sing-box 进程启动时间更新' )"
# 中断分叉标记：证书重写前先落盘 SB_STATE_AHEAD=1；keep 早退要提示
chk "证书重写前落盘分叉标记" '1' \
    "$( grep -c 'SB_STATE_AHEAD=1; save_state' "$SELF/../vps-init.sh" )"
chk "keep 早退提示上次轮换被中断" '1' \
    "$( declare -f m_genconfig | grep -c '在凭据/证书轮换中途被中断' )"
# apt：统一用 DPkg::Lock::Timeout 排队；不再用 flock 误判 dpkg 锁
chk "apt_install 带锁超时" '1' \
    "$( declare -f apt_install | grep -c 'DPkg::Lock::Timeout=300' )"
chk "apt 升级调用带锁超时" '1' \
    "$( grep -c 'apt-get -y -o DPkg::Lock::Timeout=300 upgrade' "$SELF/../vps-init.sh" )"
chk "卸载 purge 带锁超时" '1' \
    "$( declare -f cmd_uninstall | grep -c 'DPkg::Lock::Timeout=300' )"
chk "apt_wait_lock 不再用 flock 误判" '0' \
    "$( declare -f apt_wait_lock | grep -c 'flock' )"
# acme.sh：按可执行文件判断，避免目录残留导致「有目录就跳过安装」
chk "acme.sh 按可执行文件判断是否已装" '1' \
    "$( grep -c '! -x /root/.acme.sh/acme.sh' "$SELF/../vps-init.sh" )"
# 卸载：purge 失败必须计入收尾复核，不能继续报「已移除」
chk "卸载 purge 失败计入收尾复核" '4' \
    "$( declare -f cmd_uninstall | grep -c '_UNINSTALL_PURGE_FAIL' )"
chk "锁冲突提示不再教用户删锁文件" '0' \
    "$( declare -f acquire_instance_lock | grep -c '可删除该锁文件' )"

echo "=========== T36 真实环境差异防护 ==========="
# systemd 必须是 PID 1：容器/LXC 里 systemctl 存在但全返回假状态
chk "preflight 校验 systemd 作为 PID 1" '1' \
    "$( declare -f preflight | grep -c '/run/systemd/system' )"
chk "preflight 校验 apt-get 与 dpkg" '2' \
    "$( declare -f preflight | grep -c 'command -v apt-get\|command -v dpkg' )"
# dpkg 锁文件不存在时不得误判成「一直占锁」
chk "锁文件缺失视为空闲" '1' \
    "$( declare -f apt_wait_lock | grep -c 'lock-frontend.*]] || return 0' )"
# 没有全局 v6 时必须说明没下发 ip6tables 规则
chk "无全局 v6 时告警未下发 ip6tables" '1' \
    "$( declare -f m_firewall | grep -c '未下发任何 ip6tables 入站规则' )"
# socat 只影响 acme standalone，装不上不能阻断模块 7
chk "socat 安装失败只告警" '1' \
    "$( grep -c 'socat 安装失败：acme.sh 的 standalone 模式不可用' "$SELF/../vps-init.sh" )"
# keyring 必须 0644，否则非特权 apt 读不到
chk "keyring 权限 0644" '1' \
    "$( grep -c 'chmod 0644 /usr/share/keyrings/caddy-stable-archive-keyring.gpg' "$SELF/../vps-init.sh" )"
# 覆盖用户已有配置前必须留备份
chk "jail.local 覆盖前留备份" '1' \
    "$( grep -c '已备份原有 jail.local' "$SELF/../vps-init.sh" )"
chk "伪装站 index.html 覆盖前留备份" '1' \
    "$( grep -c '原 index.html 备份失败' "$SELF/../vps-init.sh" )"
# fail2ban sshd jail 必须同时覆盖 ssh.service / sshd.service 两种单元名
chk "fail2ban journalmatch 覆盖两种单元名" '1' \
    "$( grep -c 'journalmatch = _SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service' "$SELF/../vps-init.sh" )"
# NAT66：v6 只有 ULA/私网地址时也必须按 NAT 适配
chk "detect_nat 覆盖 NAT66" '1' \
    "$( declare -f detect_nat | grep -c 'NAT66' )"

echo "=========== T37 预检 / 自动调优 / 保活 / 选择性执行 ==========="
chk "端口预检忽略自家 sing-box/caddy" '1' \
    "$( declare -f check_port_conflicts | grep -c 'sing-box\|caddy' )"
chk "端口冲突默认 die、可显式忽略" '2' \
    "$( declare -f check_port_conflicts | grep -c 'ignore-port-conflict' )"
chk "tcpfit 已调优三重判定" '1' \
    "$( declare -f feature_done | grep -c '99-tcpfit.conf' )"
chk "tcpfit 自动调优带 --role proxy" '4' \
    "$( declare -f m_tcp | grep -c 'tune --role proxy' )"
chk "tcpfit 调优标记进状态文件" '2' \
    "$( grep -c 'TCPFIT_APPLIED=1; save_state' "$SELF/../vps-init.sh" )"
chk "保活低内存/NAT 推荐" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e
keepalive_recommended; echo $?' _ "$SELF/../vps-init.sh" )"
chk "保活单元含 Restart=always" '2' \
    "$( declare -f install_keepalive_if_needed | grep -c 'Restart=always' )"
chk "看门狗 2 分钟巡检" '1' \
    "$( declare -f install_keepalive_if_needed | grep -c 'OnUnitActiveSec=2min' )"
chk "卸载清理保活单元" '2' \
    "$( declare -f cmd_uninstall | grep -c 'vps-init-keepalive' )"
chk "--only sub 映射到模块 9" '9' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; ONLY_FEATURES=sub; apply_only_features; printf %s "$MODULES_ARG"' _ "$SELF/../vps-init.sh" )"
chk "--only tcpfit 映射到模块 5" '5' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; ONLY_FEATURES=tcpfit; apply_only_features; printf %s "$MODULES_ARG"' _ "$SELF/../vps-init.sh" )"
chk "--only 与 --modules 冲突被拒" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e; ONLY_FEATURES=sub; MODULES_ARG=1; ( apply_only_features ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "已跑过检测：--rerun-done 强制重跑" '0' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; TCPFIT_APPLIED=1; RERUN_DONE=1; decide_done tcpfit x; echo $?' _ "$SELF/../vps-init.sh" )"
chk "已跑过检测：--skip-done 跳过" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e; TCPFIT_APPLIED=1; SKIP_DONE=1; decide_done tcpfit x; echo $?' _ "$SELF/../vps-init.sh" )"

echo "=========== T39 协议选择 ==========="
chk "只选 vless 时 hy2 节点被过滤" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; PROTOCOLS=vless; NAT_ACTIVE=1; NAT_V4_SERVICES=hy2; set +e; nat_ip_needs 1.2.3.4 hy2; echo $?' _ "$SELF/../vps-init.sh" )"
chk "只选 hy2 时 vless 节点被过滤" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; PROTOCOLS=hy2; NAT_ACTIVE=1; NAT_V4_SERVICES=vless; set +e; nat_ip_needs 1.2.3.4 vless; echo $?' _ "$SELF/../vps-init.sh" )"
chk "非法协议被拒" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e; PROTOCOLS=trojan; ( validate_protocols ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "重复协议被拒" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e; PROTOCOLS=vless,vless; ( validate_protocols ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "服务端入站按协议门控" '5' \
    "$( declare -f render_config | grep -c 'protocol_enabled' )"
chk "客户端出站按协议门控" '5' \
    "$( declare -f render_client_outbounds | grep -c 'protocol_enabled' )"
chk "防火墙按协议门控（含跳跃仅在启用 hy2 时生效）" '14' \
    "$( declare -f m_firewall | grep -c 'protocol_enabled' )"
chk "摘要节点段按协议门控" '15' \
    "$( declare -f m_summary | grep -c 'protocol_enabled' )"

echo "=========== T40 交互式功能向导 ==========="
chk "功能向导存在且仅在 tty 下触发" '2' \
    "$( declare -f interactive_feature_wizard | grep -c 'stdin_is_tty\|ASSUME_YES' )"
chk "向导在 NAT 向导之前调用" '1' \
    "$( declare -f main | grep -c 'interactive_feature_wizard' )"
chk "协议可选 vless/hy2" '8' \
    "$( declare -f interactive_feature_wizard | grep -cE 'vless|hy2' )"
chk "tcpfit 可选一键调优" '1' \
    "$( declare -f interactive_feature_wizard | grep -c 'TCPFIT_APPLY=oneclick' )"
chk "保活按机器推荐" '1' \
    "$( declare -f interactive_feature_wizard | grep -c 'keepalive_recommended' )"
chk "端口预检可交互关闭" '1' \
    "$( declare -f interactive_feature_wizard | grep -c 'PORT_CHECK=0' )"
chk "keep 模式提示协议漂移" '1' \
    "$( declare -f m_genconfig | grep -c '与 .* 里的实际协议不一致' )"
chk "仅 hy2 时提示回落站无作用" '1' \
    "$( declare -f m_reality | grep -c 'Reality 回落站对 Hysteria2 没有实际作用' )"

echo "=========== T41 NAT 收尾（P0） ==========="
chk "受限族跳跃提示不再谎称映射失效" '1' \
    "$( grep -c '受限族仍按 --nat-map' "$SELF/../vps-init.sh" )"
chk "NAT + --ips 填 BIND_MAP" '10.0.0.5' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; NAT_ACTIVE=1; IP_LIST=1.2.3.4
collect_local_addrs() { printf "%s\n" 10.0.0.5; }; detect_ips >/dev/null 2>&1
printf %s "${BIND_MAP[1.2.3.4]:-}"' _ "$SELF/../vps-init.sh" )"
chk "非 NAT 时 --ips 不写 BIND_MAP" '0' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; NAT_ACTIVE=0; IP_LIST=1.2.3.4
collect_local_addrs() { printf "%s\n" 10.0.0.5; }; detect_ips >/dev/null 2>&1
printf %s "${#BIND_MAP[@]}"' _ "$SELF/../vps-init.sh" )"

echo "=========== T42 AnyTLS 协议 ==========="
chk "AnyTLS 进入协议白名单" '7' \
    "$( grep -c 'vless|hy2|anytls' "$SELF/../vps-init.sh" )"
chk "AnyTLS 服务端入站" '1' \
    "$( grep -c '^json_anytls_inbound()' "$SELF/../vps-init.sh" )"
chk "AnyTLS 客户端出站" '1' \
    "$( grep -c '^json_anytls_out()' "$SELF/../vps-init.sh" )"
chk "AnyTLS 链接格式" '1' \
    "$( declare -f anytls_link_for | grep -c 'anytls://' )"
chk "AnyTLS 接入防火墙" '2' \
    "$( declare -f m_firewall | grep -c 'ANYTLS_PORT' )"
chk "AnyTLS 接入 NAT 端口清单" '1' \
    "$( declare -f apply_nat_adaptation | grep -c 'ANYTLS_PORT' )"
chk "向导可选 AnyTLS" '4' \
    "$( declare -f interactive_feature_wizard | grep -cF 'anytls' )"
chk "AnyTLS 凭据轮换" '1' \
    "$( declare -f rotate_session_credentials | grep -c 'ANYTLS_PW' )"
chk "三协议同时渲染" '3' \
    "$( bash "$SELF/../vps-init.sh" --print-outbounds --ips 1.2.3.4 --protocols vless,hy2,anytls 2>/dev/null | grep -o '"type": "[a-z0-9-]*"' | grep -cE 'vless|hysteria2|anytls' )"

echo "=========== T43 节点增删 / 清单 ==========="
chk "--node-add 追加协议" 'vless,anytls' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; PROTOCOLS=vless; NODE_OP=add; NODE_PROTO=anytls; apply_node_op; printf %s "$PROTOCOLS"' _ "$SELF/../vps-init.sh" )"
chk "--node-add 幂等" 'vless' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; PROTOCOLS=vless; NODE_OP=add; NODE_PROTO=vless; apply_node_op; printf %s "$PROTOCOLS"' _ "$SELF/../vps-init.sh" )"
chk "--node-del 移除协议" 'vless' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; PROTOCOLS=vless,hy2; NODE_OP=del; NODE_PROTO=hy2; apply_node_op; printf %s "$PROTOCOLS"' _ "$SELF/../vps-init.sh" )"
chk "--node-del 不能删最后一个" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e; PROTOCOLS=vless; NODE_OP=del; NODE_PROTO=vless; ( apply_node_op ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "节点清单包含协议与端口" '2' \
    "$( declare -f show_node_list | grep -c '协议\|端口' )"

echo "=========== T44 NAT P1 收尾 ==========="
chk "ssh-only 族登记外部 SSH 端口" '1' \
    "$( declare -f interactive_nat_wizard | grep -c 'SSH 外部端口（内外同号' )"
chk "卸载清扫残留整段 DNAT" '1' \
    "$( declare -f cmd_uninstall | grep -c '残留端口跳跃 DNAT' )"
chk "doctor 报告残留 DNAT" '1' \
    "$( declare -f cmd_doctor | grep -c '发现残留端口跳跃 DNAT' )"

echo "=========== T45 Shadowsocks 2022 ==========="
chk "SS2022 进入协议白名单" '7' \
    "$( grep -c 'vless|hy2|anytls|ss' "$SELF/../vps-init.sh" )"
chk "SS2022 服务端入站" '1' \
    "$( grep -c '^json_ss_inbound()' "$SELF/../vps-init.sh" )"
chk "SS2022 客户端出站" '1' \
    "$( grep -c '^json_ss_out()' "$SELF/../vps-init.sh" )"
chk "SS2022 链接为 SIP002" '1' \
    "$( declare -f ss_link_for | grep -c 'ss://' )"
chk "SS2022 方法为 2022-blake3-aes-128-gcm" '1' \
    "$( grep -c '2022-blake3-aes-128-gcm' "$SELF/../vps-init.sh" )"
chk "SS2022 接入防火墙" '5' \
    "$( declare -f m_firewall | grep -c 'SS_PORT' )"
chk "向导可选 SS2022" '1' \
    "$( declare -f interactive_feature_wizard | grep -cF '4 | ss' )"
chk "节点增删支持 ss" '1' \
    "$( declare -f apply_node_op | grep -cF 'anytls | ss' )"
chk "四协议同时渲染" '4' \
    "$( bash "$SELF/../vps-init.sh" --print-outbounds --ips 1.2.3.4 --protocols vless,hy2,anytls,ss 2>/dev/null | grep -o '"type": "[a-z0-9-]*"' | grep -cE 'vless|hysteria2|anytls|shadowsocks' )"

echo "=========== T46 TUIC ==========="
chk "TUIC 进入协议白名单" '7' \
    "$( grep -c 'vless|hy2|anytls|ss|tuic' "$SELF/../vps-init.sh" )"
chk "TUIC 服务端入站" '1' \
    "$( grep -c '^json_tuic_inbound()' "$SELF/../vps-init.sh" )"
chk "TUIC 客户端出站" '1' \
    "$( grep -c '^json_tuic_out()' "$SELF/../vps-init.sh" )"
chk "TUIC 链接格式" '1' \
    "$( declare -f tuic_link_for | grep -c 'tuic://' )"
chk "TUIC 接入防火墙（UDP）" '1' \
    "$( declare -f m_firewall | grep -c 'dport \"\$TUIC_PORT\"' )"
chk "向导可选 TUIC" '1' \
    "$( declare -f interactive_feature_wizard | grep -cF '5 | tuic' )"
chk "节点增删支持 tuic" '2' \
    "$( declare -f apply_node_op | grep -cF 'tuic' )"
chk "五协议同时渲染" '5' \
    "$( bash "$SELF/../vps-init.sh" --print-outbounds --ips 1.2.3.4 --protocols vless,hy2,anytls,ss,tuic 2>/dev/null | grep -o '"type": "[a-z0-9-]*"' | grep -cE 'vless|hysteria2|anytls|shadowsocks|tuic' )"

echo "=========== T47 TUI ==========="
chk "TUI 入口 --tui" '1' \
    "$( grep -c -- '--tui) TUI=1' "$SELF/../vps-init.sh" )"
chk "TUI 主循环存在" '1' \
    "$( grep -c '^run_tui()' "$SELF/../vps-init.sh" )"
chk "TUI 协议面板" '1' \
    "$( declare -f tui_protocols | grep -c 'checklist' )"
chk "TUI tcpfit 面板" '2' \
    "$( declare -f tui_tcpfit | grep -c '一键调优' )"
chk "TUI 保活面板" '1' \
    "$( declare -f tui_keepalive | grep -c 'vps-init-keepalive' )"
chk "TUI 模块面板" '1' \
    "$( declare -f tui_deploy | grep -c -- '--modules' )"
chk "TUI 入口做 root 校验" '1' \
    "$( declare -f main | grep -c 'TUI 需要 root' )"
chk "帮助包含 --tui" '1' \
    "$( grep -c -- '--tui                 打开终端图形面板' "$SELF/../vps-init.sh" )"

echo "=========== T48 TUI 优化 / 保留凭据 ==========="
chk "--preserve-secrets 保留与轮换分支都在模块6（含证书保留）" '4' \
    "$( declare -f m_singbox | grep -c 'PRESERVE_SECRETS' )"
chk "TUI 协议面板使用保留凭据" '1' \
    "$( declare -f tui_protocols | grep -c 'preserve-secrets' )"
chk "TUI 端口预检是真检查" '2' \
    "$( declare -f tui_ports | grep -c 'ss -H\|被占用' )"
chk "TUI 菜单使用端口预检" '1' \
    "$( declare -f run_tui | grep -c 'tui_ports' )"
chk "TUI 部署面板可选 keep/new" '1' \
    "$( declare -f tui_deploy | grep -c 'config-mode' )"
chk "TUI 标题显示服务状态" '1' \
    "$( declare -f run_tui | grep -c 'sing-box: ' )"
chk "帮助包含 --preserve-secrets" '1' \
    "$( grep -c -- '^  --preserve-secrets ' "$SELF/../vps-init.sh" )"

echo "=========== T49 NAT 多网卡 ==========="
chk "显式 bind 地址优先（v4）" '10.9.9.9' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; BIND_ADDR_V4=10.9.9.9; local_bind_addr 4 10.0.0.5' _ "$SELF/../vps-init.sh" )"
chk "显式 bind 地址优先（v6）" 'fd00::9' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; BIND_ADDR_V6=fd00::9; local_bind_addr 6 fd00::5' _ "$SELF/../vps-init.sh" )"
chk "容器网卡识别" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; iface_is_virtual docker0 && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "物理网卡不误判" '0' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; iface_is_virtual eth0 && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "CLI 提供 bind 地址覆盖（含校验错误提示）" '6' \
    "$( grep -c -- '--bind-addr-v' "$SELF/../vps-init.sh" )"

echo "=========== T50 Komari 探针 ==========="
chk "探针模块已注册" '1' \
    "$( grep -c '^m_probe()' "$SELF/../vps-init.sh" )"
chk "探针安装传 --month-rotate" '1' \
    "$( declare -f m_probe | grep -c -- '--month-rotate' )"
chk "探针重置日支持手动指定" '2' \
    "$( declare -f m_probe | grep -c 'PROBE_ROTATE_DAY' )"
chk "--only probe 映射到模块 10" '10' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; ONLY_FEATURES=probe; apply_only_features; printf %s "$MODULES_ARG"' _ "$SELF/../vps-init.sh" )"
chk "重置日 5 合法" '5' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; PROBE_ROTATE_DAY=5; printf %s "$PROBE_ROTATE_DAY"' _ "$SELF/../vps-init.sh" )"
chk "重置日 0 被拒" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e; ( parse_cli_args --probe-rotate-day 0 ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "重置日 32 被拒" '1' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; set +e; ( parse_cli_args --probe-rotate-day 32 ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0' _ "$SELF/../vps-init.sh" )"
chk "探针已装检测" '2' \
    "$( declare -f feature_done | grep -c 'komari-agent' )"
chk "TUI 探针面板" '1' \
    "$( declare -f tui_probe | grep -c '自动发现 Token' )"

echo "=========== T52 保活关闭清理 ==========="
chk "off 会停用看门狗 timer" '1' \
    "$( declare -f install_keepalive_if_needed | grep -c 'disable --now vps-init-keepalive.timer' )"
chk "off 会删 drop-in" '1' \
    "$( declare -f install_keepalive_if_needed | grep -c 'rm -f /etc/systemd/system/sing-box.service.d/20-keepalive.conf' )"
chk "off 会删看门狗单元" '1' \
    "$( declare -f install_keepalive_if_needed | grep -c 'rm -f /etc/systemd/system/vps-init-keepalive.service' )"
chk "off 后 daemon-reload" '2' \
    "$( declare -f install_keepalive_if_needed | grep -c 'daemon-reload' )"

echo "=========== T53 TUI 完善 / 重跑选择 ==========="
chk "协议面板可选轮换凭据" '1' \
    "$( declare -f tui_protocols | grep -c '是否同时更新密码/密钥' )"
chk "协议面板保留凭据分支" '1' \
    "$( declare -f tui_protocols | grep -c 'preserve-secrets' )"
chk "部署面板明确轮换凭据" '1' \
    "$( declare -f tui_deploy | grep -c '更新 sing-box 配置与密码/密钥' )"
chk "TUI 诊断面板" '1' \
    "$( declare -f tui_doctor | grep -c -- '--doctor' )"
chk "TUI 日志面板" '1' \
    "$( declare -f tui_logs | grep -c 'journalctl -u sing-box' )"
chk "菜单含诊断/日志" '1' \
    "$( declare -f run_tui | grep -c '诊断（doctor）\|sing-box 日志' )"
chk "--yes 默认 keep 不覆盖配置" 'keep' \
    "$( d=$(mktemp -d); : > "$d/s"; : > "$d/c"; RERUN_MODE=''; ASSUME_YES=1; STATE_FILE="$d/s"; SB_CONF="$d/c"; choose_rerun_mode >/dev/null 2>&1; printf %s "$RERUN_MODE"; rm -rf "$d" )"
chk "--config-mode new 明确生效" 'new' \
    "$( RERUN_MODE=new; ASSUME_YES=1; STATE_FILE=/nonexistent; SB_CONF=/nonexistent; choose_rerun_mode >/dev/null 2>&1; printf %s "$RERUN_MODE" )"

echo "=========== T54 TUI NAT/域名 ==========="
chk "--nat-wizard-only 入口" '1' \
    "$( grep -c -- '--nat-wizard-only) NAT_ONLY=1' "$SELF/../vps-init.sh" )"
chk "NAT_ONLY 只跑向导并退出" '1' \
    "$( declare -f main | grep -c 'NAT 端口配置已保存' )"
chk "TUI NAT 向导面板" '1' \
    "$( declare -f tui_nat | grep -c 'nat-wizard-only' )"
chk "TUI 域名设置 v4/v6" '4' \
    "$( declare -f tui_domain | grep -c 'CLIENT_DOMAIN_V[46]' )"
chk "域名输入做格式校验" '2' \
    "$( declare -f tui_domain | grep -c 'is_hostname' )"
chk "菜单含 NAT/域名" '1' \
    "$( declare -f run_tui | grep -c 'NAT 端口向导' )"

echo "=========== T55 维护：回滚/卸载 ==========="
chk "--rollback-config 入口" '1' \
    "$( grep -c -- '--rollback-config) ROLLBACK_CONFIG=1' "$SELF/../vps-init.sh" )"
chk "回滚前备份当前配置" '1' \
    "$( declare -f cmd_rollback_config | grep -c 'pre-rollback' )"
chk "回滚后 sing-box check" '1' \
    "$( declare -f cmd_rollback_config | grep -c 'sing-box check -c' )"
chk "校验失败自动还原" '1' \
    "$( declare -f cmd_rollback_config | grep -c '已还原当前配置' )"
chk "TUI 维护子菜单" '1' \
    "$( declare -f tui_maint | grep -c '回滚 sing-box 配置' )"
chk "TUI 卸载保留状态" '2' \
    "$( declare -f tui_maint | grep -c -- '--uninstall --yes' )"
chk "TUI 卸载可清状态" '1' \
    "$( declare -f tui_maint | grep -c -- '--purge-state' )"
chk "菜单含维护" '1' \
    "$( declare -f run_tui | grep -c '维护（回滚/卸载）' )"

echo "=========== T51 模块 10 交互与探针漂移 ==========="
chk "菜单可切换模块 10" '1' \
    "$( declare -f menu_select | grep -c '10)' )"
chk "全选包含 10 个模块" '1' \
    "$( declare -f menu_select | grep -c '1 1 1 1 1 1 1 1 1 1' )"
chk "全不选包含 10 个模块" '1' \
    "$( declare -f menu_select | grep -c '0 0 0 0 0 0 0 0 0 0' )"
chk "帮助有效值 1-10" '1' \
    "$( grep -c '有效值 1-10' "$SELF/../vps-init.sh" )"
chk "探针参数漂移提示" '1' \
    "$( declare -f m_probe | grep -c '要切换请加 --rerun-done' )"

echo "=========== T37 NAT 分族行为矩阵 ==========="
# 受限族：脚本不给它下发 DNAT / server_ports，跳跃段必须为空（否则客户端会拿到连不上的段）
chk "受限族不返回跳跃段" '' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=0; NAT_V6_OPEN=0; HOP_RANGE='30000:50000'; hop_range_for_ip 1.2.3.4 )"
chk "全开放族保留跳跃段" '30000:50000' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=1; NAT_V6_OPEN=0; HOP_RANGE='30000:50000'; hop_range_for_ip 1.2.3.4 )"
chk "v6 受限族不返回跳跃段" '' \
    "$( NAT_ACTIVE=1; NAT_V4_OPEN=1; NAT_V6_OPEN=0; HOP_RANGE='30000:50000'; hop_range_for_ip 2606:4700::1 )"
# 手工把 state 改成大写后，前置拦截仍要生效（否则两族 ssh-only 会继续部署出空配置）
chk "ssh-only 大写也能被前置拦截" '1' \
    "$( MANAGE_ONLY=0; NAT_V4_SERVICES='SSH-ONLY'; NAT_V6_SERVICES='ssh-only'; \
        ( die_if_no_proxy_family ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0 )"
# NAT + --ips：对外地址不变，但 BIND_MAP 必须补上本机落地地址（hy2 不能 bind 公网 IP）
chk "NAT + --ips 生成 BIND_MAP" '10.0.0.5' \
    "$( NAT_ACTIVE=1; IP_LIST='1.2.3.4'; collect_local_addrs() { printf '10.0.0.5\n'; }; \
        detect_ips >/dev/null 2>&1; printf '%s' "${BIND_MAP[1.2.3.4]:-}" )"
chk "NAT + --ips 不改对外地址" '1.2.3.4' \
    "$( NAT_ACTIVE=1; IP_LIST='1.2.3.4'; collect_local_addrs() { printf '10.0.0.5\n'; }; \
        detect_ips >/dev/null 2>&1; printf '%s' "${NODE_IPS[0]:-}" )"
chk "非 NAT + --ips 不写 BIND_MAP" '' \
    "$( NAT_ACTIVE=0; IP_LIST='1.2.3.4'; detect_ips >/dev/null 2>&1; printf '%s' "${BIND_MAP[1.2.3.4]:-}" )"

echo "=========== T56 协议正确性补丁 ==========="
# 端口唯一性：两个启用协议同端口必须在写配置前拦住（check 不做 bind）
chk "vless 与 anytls 同端口被拒" '1' \
    "$( PROTOCOLS='vless,anytls'; VLESS_PORT=443; ANYTLS_PORT=443; HY2_PORT=16407; SS_PORT=8445; TUIC_PORT=8446; SSH_PORT=22; FALLBACK_PORT=8443; MOD_ON=(1 1 1 1 1 1 1 1 1 1); \
        ( validate_port_uniqueness ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0 )"
chk "不同端口放行" '0' \
    "$( PROTOCOLS='vless,anytls'; VLESS_PORT=443; ANYTLS_PORT=8444; HY2_PORT=16407; SS_PORT=8445; TUIC_PORT=8446; SSH_PORT=22; FALLBACK_PORT=8443; MOD_ON=(1 1 1 1 1 1 1 1 1 1); \
        ( validate_port_uniqueness ) >/dev/null 2>&1; echo $? )"
chk "SSH 与代理同端口被拒" '1' \
    "$( PROTOCOLS='vless'; VLESS_PORT=51736; ANYTLS_PORT=8444; HY2_PORT=16407; SS_PORT=8445; TUIC_PORT=8446; SSH_PORT=51736; FALLBACK_PORT=8443; MOD_ON=(1 1 1 1 1 1 1 1 1 1); \
        ( validate_port_uniqueness ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0 )"
# 版本比较：必须按数值而非字符串（1.9.0 字符串比 1.12.0 大）
chk "version_ge 1.14.8 >= 1.13.0" '1' "$( version_ge 1.14.8 1.13.0 && echo 1 || echo 0 )"
chk "version_ge 1.9.0 < 1.12.0" '0' "$( version_ge 1.9.0 1.12.0 && echo 1 || echo 0 )"
chk "anytls 要求 >=1.12" '1.12.0' "$( PROTOCOLS='anytls'; HOP_RANGE=''; singbox_required_version )"
# 客户端字段（指纹数组 1.13 / hop_interval_max 1.14）不得抬高服务端下限
chk "hy2 不因客户端字段抬高服务端下限" '1.0.0' "$( PROTOCOLS='hy2'; HOP_RANGE=''; singbox_required_version )"
chk "端口跳跃不抬高服务端下限" '1.0.0' "$( PROTOCOLS='hy2'; HOP_RANGE='30000:50000'; singbox_required_version )"
# 链接字段：anytls 有指纹走 hpkp；tuic 明确 udp_relay_mode
chk "anytls 链接用 hpkp" '1' \
    "$( CERT_SHA256='abc123'; CERT_CN='bing.com'; NODE_IPS=('1.2.3.4'); T_ANY=('n1'); ANYTLS_PW='p'; CLIENT_DOMAIN=''; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''; FORCE_IP=1; NAT_ACTIVE=0; \
        anytls_link_for 0 | grep -c 'hpkp=abc123' )"
chk "tuic 链接带 udp_relay_mode" '1' \
    "$( CERT_CN='bing.com'; NODE_IPS=('1.2.3.4'); T_TUIC=('n1'); TUIC_UUID='u'; TUIC_PW='p'; CLIENT_DOMAIN=''; CLIENT_DOMAIN_V4=''; CLIENT_DOMAIN_V6=''; FORCE_IP=1; NAT_ACTIVE=0; \
        tuic_link_for 0 | grep -c 'udp_relay_mode=native' )"
# doctor/status 按协议门控：只跑 ss/tuic 的机器不应因 Reality/hy2 为空报 fail
# 5 处凭据 + 6 处端口（ss 含 TCP+UDP）+ 1 处证书 + 跳跃检查，共 13 处协议门控
chk "doctor 检查按协议门控" '14' \
    "$( declare -f cmd_doctor | grep -c 'protocol_enabled vless\|protocol_enabled hy2\|protocol_enabled anytls\|protocol_enabled ss\|protocol_enabled tuic' )"
chk "status JSON 端口含新协议" '3' \
    "$( declare -f cmd_status_json | grep -o 'j_lit anytls\|j_lit ss\|j_lit tuic' | wc -l | tr -d ' ' )"
chk "模块9 凭据守卫按协议判断" '1' \
    "$( declare -f m_summary | grep -c '缺少节点凭据（\${_miss}）' )"

echo "=========== T57 端口跳跃默认关闭 / 备选开启 ==========="
chk "默认值为空（默认关闭）" '1' \
    "$( grep -c 'HOP_RANGE="${HOP_RANGE:-}"' "$SELF/../vps-init.sh" )"
chk "--hop 开启默认区间" '30000:50000' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; parse_cli_args --print-outbounds --hop >/dev/null 2>&1; printf "%s" "$HOP_RANGE"' _ "$SELF/../vps-init.sh" )"
chk "--hop-range 自定义区间" '28000:29000' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; parse_cli_args --print-outbounds --hop-range 28000:29000 >/dev/null 2>&1; printf "%s" "$HOP_RANGE"' _ "$SELF/../vps-init.sh" )"
chk "--no-hop 关闭" '' \
    "$( bash -c 'source "$1" >/dev/null 2>&1; parse_cli_args --print-outbounds --hop --no-hop >/dev/null 2>&1; printf "%s" "$HOP_RANGE"' _ "$SELF/../vps-init.sh" )"
chk "--hop 也会记为命令行显式指定" '1'     "$( bash -c 'source "$1" >/dev/null 2>&1; parse_cli_args --print-outbounds --hop >/dev/null 2>&1; printf "%s" "${CLI_SET[HOP_RANGE]:-0}"' _ "$SELF/../vps-init.sh" )"
chk "防火墙声明关闭时不开放整段 UDP / 不 DNAT" '1' \
    "$( declare -f m_firewall | grep -c '端口跳跃未启用（默认）' )"
chk "防火墙仅在 HOP_RANGE 非空时放行与 DNAT" '2' \
    "$( declare -f m_firewall | grep -c '\-n \$HOP_RANGE && \$hop_fw -eq 1' )"
chk "交互向导询问端口跳跃（默认沿用现状：未开启时默认否）" '1' \
    "$( declare -f interactive_feature_wizard | grep -c 'Hysteria2 端口跳跃（整段 UDP 放行 + DNAT；默认关闭）？" "$_hop_def"' )"
chk "TUI 提供端口跳跃面板" '1' \
    "$( declare -f run_tui | grep -c 'tui_hop' )"
chk "TUI 端口跳跃面板三选项（开/自定义/关）" '3' \
    "$( declare -f tui_hop | grep -cE '_tui_apply_hop --hop-range|_tui_apply_hop --no-hop' )"
chk "TUI 应用时同步模块 3/8/9 且不轮换凭据" '1' \
    "$( declare -f _tui_apply_hop | grep -c -- '--modules 3,8,9 --config-mode new' )"
chk "帮助列出 --hop 并写明默认关闭" '2' \
    "$( grep -cE '^  --hop |--hop-range A:B.*默认关闭' "$SELF/../vps-init.sh" )"
chk "文档写明端口跳跃默认关闭" '3' \
    "$( grep -c '端口跳跃默认关闭' "$SELF/../overview.md" )"
# 文档不再残留「开全开放族就默认带跳跃段」的旧表述
chk "文档无「默认端口 + 跳跃」旧表述" '0' \
    "$( grep -c '默认端口 + 跳跃' "$SELF/../overview.md" )"
# 未启用 hy2 时向导不问跳跃（避免无意义的提问）
chk "向导仅在启用 hy2 时询问端口跳跃" '1' \
    "$( declare -f interactive_feature_wizard | grep -c 'if ! protocol_enabled hy2' )"
# TUI 面板：未启用 hy2 时给出提示
chk "TUI 跳跃面板提示未启用 hy2 不生效" '2' \
    "$( declare -f tui_hop | grep -c '开启跳跃不会生效' )"
# TUI 应用后按退出码如实提示，不谎报已应用
chk "TUI 应用跳跃失败时提示未完成" '2' \
    "$( declare -f _tui_apply_hop | grep -cE '端口跳跃设置未完成|端口跳跃设置已应用' )"
chk "TUI 应用跳跃检查子脚本退出码" '1' \
    "$( declare -f _tui_apply_hop | grep -c '|| rc=\$?' )"

echo "=========== T58 多协议清理 / 状态 / 体检覆盖 ==========="
# 模块 3 按 protocol_enabled 逐协议放行，卸载必须对称删干净（否则卸载后端口仍敞开）
chk "卸载清理 anytls 端口放行" '1' \
    "$( declare -f cmd_uninstall | grep -cF 'dport "$ANYTLS_PORT" -j ACCEPT' )"
chk "卸载清理 ss 端口放行（tcp+udp）" '2' \
    "$( declare -f cmd_uninstall | grep -cF 'dport "$SS_PORT" -j ACCEPT' )"
chk "卸载清理 tuic 端口放行" '1' \
    "$( declare -f cmd_uninstall | grep -cF 'dport "$TUIC_PORT" -j ACCEPT' )"
chk "卸载预告列出新协议端口" '1' \
    "$( declare -f cmd_uninstall | grep -cF 'anytls / ss / tuic' )"
# --status 展示新协议端口与协议清单，监听端口过滤也含它们
chk "show_status 状态键含新协议端口" '1' \
    "$( declare -f show_status | grep -cF 'ANYTLS_PORT|SS_PORT|TUIC_PORT' )"
chk "show_status 展示协议清单" '1' \
    "$( declare -f show_status | grep -cF '(PROTOCOLS|SSH_PORT' )"
chk "show_status 监听过滤含新协议端口" '1' \
    "$( declare -f show_status | grep -cF '|${ANYTLS_PORT}|${SS_PORT}|${TUIC_PORT}|' )"
# doctor 残留整段 DNAT 要查 v4 / v6 两族（此前只查 v4）
chk "doctor 残留 DNAT 检查覆盖两族" '1' \
    "$( declare -f cmd_doctor | grep -cF 'for _stale_fam in 4 6' )"
chk "doctor 残留 v6 使用已捕获规则集" '1' \
    "$( declare -f cmd_doctor | grep -cF '_stale_src="$_nat6"' )"

echo "=========== T59 NAT 校验文案与共用端口告警（新协议） ==========="
# 共用外部端口告警必须覆盖新协议：此前循环只有 vless/hy2/ssh/fallback
chk "anytls 与 vless 共用外部端口会告警" '1' \
    "$( parse_nat_map 'anytls=30443,vless=30443' 2>&1 | grep -c '共用' )"
chk "共用端口告警循环含新协议" '1' \
    "$( declare -f warn_shared_ext_ports | grep -cF 'for kk in vless hy2 anytls ss tuic ssh fallback' )"
chk "--nat-map 错误文案列出新协议" '2' \
    "$( grep -cF '只支持 vless / hy2 / anytls / ss / tuic / ssh / fallback' "$SELF/../vps-init.sh" )"
chk "--nat-services 错误文案列出新协议" '2' \
    "$( grep -cF '只支持 vless / hy2 / anytls / ss / tuic / ssh-only' "$SELF/../vps-init.sh" )"
chk "无旧的 nat-map 支持列表残留" '0' \
    "$( grep -cF '只支持 vless / hy2 / ssh / fallback' "$SELF/../vps-init.sh" )"
chk "无旧的 nat-services 支持列表残留" '0' \
    "$( grep -cF '只支持 vless / hy2 / ssh-only' "$SELF/../vps-init.sh" )"

echo "=========== T60 NAT 向导多协议一致性 ==========="
# 向导只保留一个协议时，候选必须来自当前启用的协议（写死 vless/hy2 在多协议机型上会生成空节点）
chk "向导单协议候选按启用协议生成" '1' \
    "$( declare -f interactive_nat_wizard | grep -cF 'for _pk in vless hy2 anytls ss tuic;' )"
chk "不再写死「只保留 vless 还是 hy2」" '0' \
    "$( grep -cF '只保留 vless 还是 hy2' "$SELF/../vps-init.sh" )"
chk "向导不为未启用的代理协议问端口" '1' \
    "$( declare -f interactive_nat_wizard | grep -cF 'protocol_enabled "$k" || continue' )"
chk "帮助列出 nat-services 全部协议" '1' \
    "$( grep -cF 'vless / hy2 / anytls / ss / tuic 任一或组合' "$SELF/../vps-init.sh" )"
chk "文档列出 nat-services 全部协议" '1' \
    "$( grep -cF '`vless` / `hy2` / `anytls` / `ss` / `tuic` 任一或逗号组合' "$SELF/../overview.md" )"

echo "=========== T61 沙箱桩 Linux 可移植性 ==========="
# debconf 桩必须消费 stdin：否则 `echo | debconf-set-selections` 在 Linux + pipefail 下
# 会偶发 SIGPIPE(141)，verify 层出现随机假红（vmiss4 真机实测复现，约 1/20 次）
chk "debconf 桩被显式覆盖消费 stdin" '1' \
    "$( grep -cF 'bin/debconf-set-selections' "$SELF/stubs.sh" )"
chk "debconf 覆盖桩带 cat >/dev/null" '1' \
    "$( grep -cF 'cat >/dev/null\nexit 0' "$SELF/stubs.sh" )"

echo "=========== T62 单层脚本临时目录副本护栏 ==========="
chk "relocate.sh 定义重定位函数" '1' \
    "$( grep -c '^selftest_relocate_if_needed()' "$SELF/relocate.sh" )"
chk "六层脚本均挂载重定位护栏" '6' \
    "$( grep -l 'selftest_relocate_if_needed \"\$0\" \"\$@\"' "$SELF"/{run,verify,unit,renders,crlf,fuzz}.sh | wc -l | tr -d ' ' )"
chk "all.sh 导出副本守卫变量" '1' \
    "$( grep -c 'export VPS_INIT_SELFTEST_WORK=1' "$SELF/all.sh" )"
chk "重定位在 WORK 内外都防递归" '1' \
    "$( grep -c 'VPS_INIT_SELFTEST_WORK:-} == 1' "$SELF/relocate.sh" )"
chk "提供就地执行逃生阀" '2' \
    "$( grep -c 'VPS_INIT_SELFTEST_INPLACE' "$SELF/relocate.sh" )"
chk "重定位会复制被测文件与文档" '1' \
    "$( grep -c 'cp "$repo/vps-init.sh" "$repo/overview.md" "$repo/README.md"' "$SELF/relocate.sh" )"
chk "退出时回收临时目录" '2' \
    "$( grep -c 'command rm -rf -- "$work"' "$SELF/relocate.sh" )"
chk "临时目录模板固定 POSIX /tmp（避免 MSYS 盘符路径删不掉）" '2' \
    "$( grep -c 'mktemp -d "/tmp/vps-init-selftest.XXXXXX"' "$SELF/relocate.sh" "$SELF/all.sh" | grep -c ':1$' )"

echo "=========== T63 凭据轮换/保留与 keep 协议恢复 ==========="
# 新协议凭据必须同属 CRED_KEYS：否则「生成新配置」不会轮换它们，旧客户端仍可用
chk "CRED_KEYS 含全部新协议凭据" '4' \
    "$( { for k in ANYTLS_PW SS_PW TUIC_UUID TUIC_PW; do [[ " ${CRED_KEYS[*]} " == *" ${k} "* ]] && echo 1; done; } | wc -l | tr -d ' ' )"
chk "regen_credentials 1 清空 AnyTLS/SS/TUIC 凭据" '|||' \
    "$( ANYTLS_PW=a; SS_PW=b; TUIC_UUID=c; TUIC_PW=d; regen_credentials 1 >/dev/null 2>&1; printf '%s|%s|%s|%s' "$ANYTLS_PW" "$SS_PW" "$TUIC_UUID" "$TUIC_PW" )"
# --preserve-secrets 分支不得落入 regen_credentials（否则旧客户端全部失效）
chk "PRESERVE_SECRETS 分支跳过 regen 并清零轮换标记" '2' \
    "$( declare -f m_singbox | grep -c 'CRED_ROTATED=0' )"
chk "PRESERVE_SECRETS 独立分支跳过 regen" '1' \
    "$( declare -f m_singbox | grep -cF 'if [[ ${PRESERVE_SECRETS:-0} -eq 1 ]]; then' )"
# keep 恢复链纳入 PROTOCOLS，且协议一致性检查覆盖全部 5 种协议
chk "restore_server_params_for_keep 恢复 PROTOCOLS" '1' \
    "$( declare -f restore_server_params_for_keep | grep -c 'BIND_ALL PROTOCOLS' )"
chk "keep 协议一致性检查覆盖 5 种协议" '1' \
    "$( declare -f m_genconfig | grep -c 'for _pt in vless hy2 anytls ss tuic;' )"
chk "keep 不一致告警列出五协议差异" '2' \
    "$( declare -f m_genconfig | grep -c '_mismatch+=' )"
chk "监听信息按启用协议门控（模块8）" '1' \
    "$( declare -f m_genconfig | grep -c '启用协议监听' )"
chk "状态页监听信息按启用协议门控" '1' \
    "$( declare -f show_status | grep -c '未启用代理协议' )"
chk "outbounds 顺序文案与实现一致" '1' \
    "$( grep -c 'vless → hy2 → anytls → ss → tuic' "$SELF/../vps-init.sh" )"
chk "文档顺序说明与实现一致" '1' \
    "$( grep -c 'vless → hy2 → anytls → ss → tuic' "$SELF/../overview.md" )"

echo "=========== T64 多协议端口/跳段/状态机收尾 ==========="
chk "SS2022 端口唯一性含 UDP" '1' \
    "$( declare -f validate_port_uniqueness | grep -c 'udp:${SS_PORT}:ss' )"
chk "端口预检含 SS2022 UDP" '1' \
    "$( declare -f check_port_conflicts | grep -c 'udp:${SS_PORT}:ss' )"
chk "ss 与 hy2 同 UDP 端口被拒" '1' \
    "$( PROTOCOLS='ss,hy2'; SS_PORT=16407; HY2_PORT=16407; VLESS_PORT=443; ANYTLS_PORT=8444; TUIC_PORT=8446; SSH_PORT=22; FALLBACK_PORT=8443; MOD_ON=(1 1 1 1 1 1 1 1 1 1); \
        ( validate_port_uniqueness ) >/dev/null 2>&1; [[ $? -ne 0 ]] && echo 1 || echo 0 )"
chk "keep 恢复链含新协议端口" '1' \
    "$( declare -f restore_server_params_for_keep | grep -c 'PROTOCOLS ANYTLS_PORT SS_PORT TUIC_PORT' )"
chk "未启用 hy2 时清空跳跃范围" '1' \
    "$( PROTOCOLS='vless'; HOP_RANGE='30000:50000'; VLESS_PORT=443; HY2_PORT=16407; ANYTLS_PORT=8444; SS_PORT=8445; TUIC_PORT=8446; FALLBACK_PORT=8443; SSH_PORT=22; \
        ( validate_settings >/dev/null 2>&1; [[ -z $HOP_RANGE ]] && echo 1 || echo 0 ) )"
chk "跳跃范围与其他 UDP 端口重叠会告警" '2' \
    "$( PROTOCOLS='vless,hy2,ss,tuic'; HOP_RANGE='8440:8450'; VLESS_PORT=443; HY2_PORT=16407; ANYTLS_PORT=8444; SS_PORT=8445; TUIC_PORT=8446; FALLBACK_PORT=8443; SSH_PORT=22; \
        ( validate_settings ) 2>&1 | grep -cE 'tuic 端口|ss 的 UDP 端口' )"
chk "卸载无条件删新协议放行" '0' \
    "$( declare -f cmd_uninstall | grep -c 'protocol_enabled anytls\|protocol_enabled ss\|protocol_enabled tuic' )"
chk "卸载清扫历史整段放行" '1' \
    "$( declare -f cmd_uninstall | grep -c '残留端口跳跃放行' )"
chk "node-add 强制 new 并保留已有凭据" '2' \
    "$( declare -f apply_node_op | grep -cE 'RERUN_MODE=new|PRESERVE_SECRETS=1' )"
chk "preserve 模式同样保留自签证书" '1' \
    "$( declare -f m_singbox | grep -c 'ROTATE_SECRETS:-0} -eq 1 || ${PRESERVE_SECRETS:-0} -eq 1 ) && -s ${SB_DIR}/cert.crt' )"
chk "status JSON 含 protocols 与三协议凭据字段" '4' \
    "$( declare -f cmd_status_json | grep -oE 'protocols|anytls_password|ss_password|tuic_credentials' | wc -l | tr -d ' ' )"
chk "rotate-secrets 带跳跃参数会告警模块3未同步" '1' \
    "$( grep -c '端口跳跃参数会写入 state 与客户端交付，但防火墙规则不会同步' "$SELF/../vps-init.sh" )"
chk "NAT 向导 SSH 守卫用到本次映射" '1' \
    "$( declare -f interactive_nat_wizard | grep -c '_m == ssh=' )"
chk "交互向导协议默认值取现状" '1' \
    "$( declare -f interactive_feature_wizard | grep -cF '_defp+="${_defp:+,}1"' )"
chk "帮助补齐新协议端口与协议开关" '1' \
    "$( grep -c '^  --protocols LIST' "$SELF/../vps-init.sh" )"

echo "=========== T65 渲染/状态效率与体检准确性 ==========="
chk "json_escape_into 原地转义引号与反斜杠" 'a\"b\\c' \
    "$( _vpsinit_je_out=""; json_escape_into _vpsinit_je_out 'a"b\c'; printf '%s' "$_vpsinit_je_out" )"
chk "j_kv 走原地转义输出不变" '"k": "a\"b"' "$( j_kv k 'a"b' )"
chk "j_arr 原地拼接输出不变" $'[\n      "a",\n      "b"\n  ]' "$( j_arr '  ' '"a"' '"b"' )"
chk "state_escape_into / state_unescape_into 成对可逆" 'a"b\c' \
    "$( _vpsinit_se_out=""; _vpsinit_su_out=""; state_escape_into _vpsinit_se_out 'a"b\c'; state_unescape_into _vpsinit_su_out "$_vpsinit_se_out"; printf '%s' "$_vpsinit_su_out" )"
chk "内置伪装站 base64 惰性求值" '1' \
    "$( [[ -z ${BUNDLED_WEB_GZ_B64+x} ]] && declare -F bundled_web_gz_b64 >/dev/null && echo 1 || echo 0 )"
chk "write_bundled_web_page 调用惰性函数" '1' \
    "$( declare -f write_bundled_web_page | grep -cF 'bundled_web_gz_b64 | base64 -d' )"
chk "keep 恢复链单趟扫描 state.env" '1' \
    "$( declare -f restore_state_keys_for_keep | grep -c 'while IFS= read -r line' )"
chk "keep 恢复链兼容 CRLF state.env" 'old.example.com' \
    "$( _t21_env; STATE_DIR="$SELF/state-crlf-keep"; STATE_FILE="$STATE_DIR/state.env"; \
        rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; \
        printf 'DOMAIN="old.example.com"\r\n' > "$STATE_FILE"; \
        RERUN_MODE=keep; DOMAIN='new.example.com'; declare -A CLI_SET=([DOMAIN]=1); \
        restore_server_params_for_keep >/dev/null 2>&1; _r="$DOMAIN"; \
        rm -rf "$STATE_DIR"; RERUN_MODE=''; printf '%s' "$_r" )"
chk "doctor 跳跃 DNAT 同时核对范围与目标端口" '1' \
    "$( _rules=$'-A PREROUTING -p udp --dport 30000:40000 -j DNAT --to-destination :16407\n-A PREROUTING -p udp --dport 50000:60000 -j DNAT --to-destination :16407'; \
        doctor_hop_dnat_ok "$_rules" '30000:40000' '16407' && ! doctor_hop_dnat_ok "$_rules" '31000:41000' '16407' && echo 1 || echo 0 )"
chk "doctor 证书指纹检查按协议门控" '3' \
    "$( declare -f cmd_doctor | grep -c '_doc_hpkp' )"
chk "公钥校验用 bash 正则逐行（避免 SIGPIPE 误判）" '1' \
    "$( declare -f m_ssh | grep -c 'while IFS= read -r _pk_line' )"
chk "自检断言同步 keep 恢复 helper" '1' \
    "$( declare -f self_test | grep -c 'restore_state_keys_for_keep | grep -qF' )"

echo
echo "================================================"
printf '通过 %d 项，失败 %d 项\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
