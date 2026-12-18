# ============================================================
# relocate.sh —— 单层脚本「临时目录副本」运行护栏
#
# 背景：各层测试会在 .selftest/ 下反复生成/删除沙箱（etc/root/bin/state/log…）。
# all.sh 已把整套复制到系统临时目录；直接跑单层脚本时同样通过本函数把自己连同
# 被测文件复制到系统临时目录副本里执行，结束即删 —— 仓库（常在 OneDrive）内
# 不再反复生成/删除产物，避免同步/杀软锁文件与回收站包装器删除失败导致的随机假红。
#
# 用法（各层脚本顶部、解析任何参数之前）：
#   source "$(dirname "${BASH_SOURCE[0]}")/relocate.sh"
#   selftest_relocate_if_needed "$0" "$@"
# 逃生阀：VPS_INIT_SELFTEST_INPLACE=1 强制在仓库内就地执行（排障用）。
# 已在副本内（VPS_INIT_SELFTEST_WORK=1）或非仓库位置执行时直接返回。
# ============================================================
selftest_relocate_if_needed() {
    local script="$1"; shift
    [[ ${VPS_INIT_SELFTEST_WORK:-} == 1 || ${VPS_INIT_SELFTEST_INPLACE:-} == 1 ]] && return 0
    local script_dir repo work base rc=0 script_abs
    script_dir="$(cd "$(dirname "$script")" 2>/dev/null && pwd)" || return 0
    [[ -n $script_dir && $(basename "$script_dir") == .selftest ]] || return 0
    script_abs="$script_dir/$(basename "$script")"
    repo="$(cd "$script_dir/.." 2>/dev/null && pwd)" || return 0
    [[ -f $repo/vps-init.sh && -f $repo/.selftest/all.sh ]] || return 0
    # 模板固定用 POSIX /tmp（不用 TMPDIR）：Debian 上目标位置不变；Windows/MSYS 下
    # TMPDIR 里的盘符路径会让后续 rm 被沙箱拒绝，导致临时副本删不掉
    work="$(mktemp -d "/tmp/vps-init-selftest.XXXXXX" 2>/dev/null)" || return 0
    if ! mkdir -p "$work/.selftest" "$work/web" "$work/.githooks" 2>/dev/null \
       || ! cp "$repo/vps-init.sh" "$repo/overview.md" "$repo/README.md" "$work/" 2>/dev/null \
       || ! cp "$repo/.selftest/"*.sh "$work/.selftest/" 2>/dev/null; then
        command rm -rf -- "$work" 2>/dev/null || true
        return 0
    fi
    [[ -f $repo/web/index.html ]] && cp "$repo/web/index.html" "$work/web/" 2>/dev/null || true
    [[ -f $repo/.githooks/pre-commit ]] && cp "$repo/.githooks/pre-commit" "$work/.githooks/" 2>/dev/null || true
    base="$(basename "$script_abs")"
    # 子进程在独立副本内就地执行；父进程等待并保留退出码，随后回收临时目录
    ( cd "$work" && VPS_INIT_SELFTEST_WORK=1 bash "$work/.selftest/$base" "$@" ) || rc=$?
    command rm -rf -- "$work" 2>/dev/null || true
    exit "$rc"
}
