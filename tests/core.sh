#!/bin/bash
# Sing-box 内核下载/校验/替换测试：从 sb.sh 提取真实函数，用本地假压缩包（file://）代替 GitHub（bash tests/core.sh）
cd "$(dirname "$0")/.." || exit 1
source <(sed -n '/^yellow(){/p;/^blue(){/p;/^red(){/p;/^green(){/p' sb.sh; sed -n '/^sbcorekey(){/,/^}/p;/^upsbcroe(){/,/^}/p;/^sbcorecompare(){/,/^}/p;/^sbcoreconfig(){/,/^}/p;/^sbcorevalid(){/,/^}/p;/^sbcorelatest(){/,/^}/p;/^sbcorefetch(){/,/^}/p;/^sbcoreinstall(){/,/^}/p;/^v4v6_start(){/,/^}/p;/^v4v6_collect(){/,/^}/p;/^warpcheck(){/,/^}/p' sb.sh)
export LANG=en_US.UTF-8
fails=0; t(){ if [[ "$2" == "$3" ]]; then echo "PASS $1"; else echo "FAIL $1: got [$2] want [$3]"; fails=$((fails+1)); fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# mktemp 不可用时拒绝使用可预测路径，也不能继续调用网络工具
(
  mktemp(){ return 1; }
  curl(){ exit 99; }
  sbpubip(){ exit 99; }
  sbv46d= sbwarpok=
  warpcheck 2>/dev/null && exit 1
  v4v6_collect 2>/dev/null && exit 1
  [[ -z $sbv46d ]]
)
t "unsafe temporary paths rejected" "$?" 0
(
  sbactive(){ inscore=1.15.0-beta.6; }
  lapre(){ :; }
  sbcorelatest(){ if [[ $1 == pre ]]; then echo 1.15.0-beta.6; else echo 1.14.11; fi; }
  readp(){ read -r "$2"; }
  sb(){ :; }
  sbcorefetch(){ echo "$1" >> "$T/menu-download"; return 1; }
  sleep(){ :; }
  upsbcroe </dev/null >/dev/null
  upsbcroe <<< $'1\n\n2\nn\n3\n\n0' >/dev/null
  [[ ! -f "$T/menu-download" ]] || exit 1
  upsbcroe <<< $'3\nV1.15.0-beta.10\n1\ny\n2\ny\n0' >/dev/null
  [[ $(cat "$T/menu-download") == $'1.15.0-beta.10\n1.14.11\n1.15.0-beta.6' ]]
)
t "cancel, downgrade and reinstall" "$?" 0
[[ $(sbcorekey 1.15.0-rc.9) < $(sbcorekey 1.15.0) && $(sbcorekey 1.15.0-beta.10) > $(sbcorekey 1.15.0-beta.9) ]]
t "release ordering" "$?" 0
cpu=amd64
SBCORE_DIR="$T/sbox"; mkdir -p "$SBCORE_DIR"
REL="$T/rel"; SBCORE_URL="file://$REL"
# Windows（Git Bash）上的 curl 需要 Windows 路径
command -v cygpath >/dev/null 2>&1 && SBCORE_URL="file:///$(cygpath -m "$REL")"
SBCORE_QUIET=-sS
sbcorehash(){
    local archive="$REL/v$1/sing-box-$1-linux-$2.tar.gz"
    if [[ -f $archive && $1 != 1.15.13 ]]; then
        sha256sum "$archive" | awk '{print $1}'
    else
        printf '%064d\n' 0
    fi
}

# 手动更新脚本必须在通过下载和语法校验后才覆盖当前版本。
source <(sed -n '/^sbupdate_script(){/,/^}/p' sb.sh)
mkdir -p "$T/script"
installed="$T/script/sb"
printf '#!/bin/bash\necho old\n' > "$installed"
sbupdate_script "$SBCORE_URL/missing.sh" "$installed" 2>/dev/null
t 'manual update missing download preserves installed script' "$? $(bash "$installed")" '1 old'
mkdir -p "$REL"
printf '#!/bin/bash\nif then\n' > "$REL/bad.sh"
sbupdate_script "$SBCORE_URL/bad.sh" "$installed" 2>/dev/null
t 'manual update rejects invalid syntax without replacement' "$? $(bash "$installed")" '1 old'
printf '#!/bin/bash\necho new\n' > "$REL/good.sh"
sbupdate_script "$SBCORE_URL/good.sh" "$installed"
t 'manual update replaces valid script' "$? $(bash "$installed")" '0 new'
# 假内核：可执行脚本，输出与 sing-box 相同格式的版本信息
mkpkg(){ # mkpkg 版本 [broken|norun|badcheck]
local v=$1 n="sing-box-$1-linux-$cpu" chk=0
mkdir -p "$T/build/$n" "$REL/v$v"
[[ $2 == badcheck ]] && chk=1
if [[ $2 == norun ]]; then printf 'ELF-not-for-this-cpu' > "$T/build/$n/sing-box"
else printf '#!/bin/sh\n[ "$1" = check ] && exit %s\necho "sing-box version %s"\n' "$chk" "$v" > "$T/build/$n/sing-box"; fi
chmod 755 "$T/build/$n/sing-box"
tar czf "$REL/v$v/$n.tar.gz" -C "$T/build" "$n"
[[ $2 == broken ]] && head -c 40 "$REL/v$v/$n.tar.gz" > "$REL/v$v/x" && mv "$REL/v$v/x" "$REL/v$v/$n.tar.gz"
return 0
}

# 版本号格式
for v in 1.15.10 1.15.0 1.15.0-rc.1 1.15.0-alpha.17; do t "valid version $v" "$(sbcorevalid "$v" && echo ok)" "ok"; done
for v in '' v1.12.0 1.12 '1.2.3;id' '1.2.3 x' 1.13.0-dev.1 ../1.2.3; do t "invalid version [$v]" "$(sbcorevalid "$v" || echo no)" "no"; done
for v in 1.10.7 1.14.8 1.14.9 1.15.0-alpha.16; do t "manual version $v" "$(sbcorevalid "$v" && echo ok)" "ok"; done

# 最新版本：优先使用主菜单已查询的结果（不访问网络）
t "modern core retains active config" "$(sbcoreconfig 1.14)" "$SBCORE_DIR/sb.json"
t "legacy core migrates" "$(sbcoreconfig 1.10)" "$SBCORE_DIR/sb11.json"
t "modern to legacy" "$(sbcoreconfig 1.14 1.10.7)" "$SBCORE_DIR/sb10.json"
t "legacy to legacy" "$(sbcoreconfig 1.10 1.10.7)" "$SBCORE_DIR/sb.json"
t "stable fallback never beta" "$(latcore=1.15.0-beta.1; curl(){ :; }; lapre(){ :; }; sbcorelatest)" "1.14.11"
t "stale stable index" "$(latcore=1.14.8; sbcorelatest)" "1.14.11"
t "pre fallback never stable" "$(precore=1.14.9; lapre(){ :; }; sbcorelatest pre)" "1.15.0-beta.6"
(
curl(){ printf '%s' '[{"tag_name":"v1.14.12","body":"* upstream fix"},{"tag_name":"v1.14.11-beta.1","body":"* skip me"}]'; }
sbcorecompare 1.14.9 1.14.12
) > "$T/diff"
t "stable interval includes fixes only" "$(grep -c 'upstream fix' "$T/diff") $(grep -c 'skip me' "$T/diff") $(grep -c '移除 CCM' "$T/diff")" "1 0 1"
t "offline rollback" "$(curl(){ :; }; sbcorecompare 1.15.0-beta.4 1.15.0-beta.2 | grep -c '降级：')" "1"
t "same version" "$(sbcorecompare 1.14.10 1.14.10 | tail -n1)" "已是目标版本"
latcore=1.15.10 precore=1.15.0-beta.7
t "latest from menu cache" "$(sbcorelatest)" "1.15.10"
t "prerelease from menu cache" "$(sbcorelatest pre)" "1.15.0-beta.7"

# 下载成功 → 返回临时目录中的可执行文件，安装后旧内核保留为 .bak
mkpkg 1.15.10
bin=$(sbcorefetch 1.15.10 2>/dev/null); rc=$?
t "fetch ok" "$rc $([[ -x $bin ]] && echo exec)" "0 exec"
printf '#!/bin/sh\necho "sing-box version 1.11.0"\n' > "$SBCORE_DIR/sing-box"; chmod 755 "$SBCORE_DIR/sing-box"
sbcoreinstall "$bin"
t "installed new core" "$("$SBCORE_DIR/sing-box" version)" "sing-box version 1.15.10"
t "old core kept as .bak" "$("$SBCORE_DIR/sing-box.bak" version)" "sing-box version 1.11.0"
t "temp dir removed after install" "$(ls -A "$SBCORE_DIR" | grep -c '^\.core\.')" "0"

# 版本不存在（GitHub 404）：原先把错误页存成 tar.gz 后仍提示成功
cp "$SBCORE_DIR/sing-box.bak" "$SBCORE_DIR/sing-box"
out=$(sbcorefetch 1.99.0 2>&1 >/dev/null); rc=$?
t "missing version fails" "$rc" "1"
t "missing version message" "$(echo "$out" | grep -c '下载 Sing-box 1.99.0 内核失败')" "1"
t "missing version: stdout has no path" "$(sbcorefetch 1.99.0 2>/dev/null)" ""

# 压缩包损坏
mkpkg 1.15.11 broken
out=$(sbcorefetch 1.15.11 2>&1 >/dev/null); rc=$?
t "broken archive fails" "$rc $(echo "$out" | grep -c '不完整或已损坏')" "1 1"
mkpkg 1.15.13
out=$(sbcorefetch 1.15.13 2>&1 >/dev/null); rc=$?
t "checksum mismatch fails before using the archive" "$rc $(echo "$out" | grep -c 'SHA-256 不符')" "1 1"
# 无法在本机运行（架构不符等）
mkpkg 1.15.12 norun
out=$(sbcorefetch 1.15.12 2>&1 >/dev/null); rc=$?
t "unrunnable core fails" "$rc $(echo "$out" | grep -c '无法在本机运行')" "1 1"
# 格式错误的版本号不会拼进下载地址
out=$(sbcorefetch '1.2.3;id' 2>&1 >/dev/null); rc=$?
t "malformed version rejected before download" "$rc $(echo "$out" | grep -c '格式错误')" "1 1"
t "failed fetches leave no temp dirs" "$(ls -A "$SBCORE_DIR" | grep -c '^\.core\.')" "0"
t "current core untouched by failures" "$("$SBCORE_DIR/sing-box" version)" "sing-box version 1.11.0"

# 安装流程：后台下载与前台提问同时进行，结果通过文件取回（与 inssb/sbcorewait 相同的方式）
log="$SBCORE_DIR/.core-download.log"
( SBCORE_QUIET=-sS sbcorefetch 1.15.10 > "$log.out" 2> "$log" ) &
wait $!
t "background fetch writes binary path" "$([[ -x $(cat "$log.out") ]] && echo ok)" "ok"
rm -rf "$(dirname "$(dirname "$(cat "$log.out")")")" "$log" "$log.out"

# 只提取函数（CI 与 sbagent 以外的调用方式）、未设置 SBCORE_URL 时，下载地址仍指向 GitHub
# （v26.11.14 的 CI 失败：默认地址写在脚本顶层，单独使用函数时地址为空）
url=$(env -u SBCORE_URL SBCORE_DIR="$SBCORE_DIR" bash -c "source <(sed -n '/^red(){/p;/^sbcorevalid(){/,/^}/p;/^sbcorefetch(){/,/^}/p' sb.sh); cpu=amd64
  sbcorehash(){ printf '%064d\\n' 0; }; curl(){ while [[ \$# -gt 1 ]]; do shift; done; echo \"\$1\" > '$T/url'; return 22; }; sbcorefetch 1.15.10" >/dev/null 2>&1; cat "$T/url" 2>/dev/null)
t "default download URL without top-level vars" "$url" "https://github.com/SagerNet/sing-box/releases/download/v1.15.10/sing-box-1.15.10-linux-amd64.tar.gz"

# 主菜单8 升级/切换内核（upsbcroe）：路径替换到临时目录，交互与服务管理用桩函数
source <(sed -n '/^upsbcroe(){/,/^}/p' sb.sh | sed "s#/etc/s-box#$SBCORE_DIR#g")
upgrade(){ # upgrade 版本 "is-active 输出序列"（逐次取用，用完后重复最后一个）
printf '%s\n' 3 "$1" 0 > "$T/answers"; printf '%s\n' $2 > "$T/states"; : > "$T/restarts"
printf '#!/bin/sh\necho "sing-box version 1.11.0"\n' > "$SBCORE_DIR/sing-box"; chmod 755 "$SBCORE_DIR/sing-box"
rm -f "$SBCORE_DIR/sing-box.bak"; echo old-config > "$SBCORE_DIR/sb.json"; echo new-config > "$SBCORE_DIR/sb11.json"
( readp(){ local a; a=$(head -n1 "$T/answers"); sed -i 1d "$T/answers"; printf -v "$2" '%s' "$a"; }
  sb(){ exit 0; }; sbactive(){ :; }; lapre(){ inscore=1.11.0; }; sbgeodb(){ :; }; sbshare(){ :; }; sbdiag(){ :; }; sleep(){ :; }
  restartsb(){ echo restart >> "$T/restarts"; }
  systemctl(){ [[ $1 == is-active ]] || return 0; head -n1 "$T/states"; [[ $(wc -l < "$T/states") -gt 1 ]] && sed -i 1d "$T/states"; return 0; }
  latcore=1.14.10 precore=1.15.0-beta.4; sbnh=${3:-1.11}; upsbcroe ) > "$T/up.out" 2>&1
}
mkpkg 1.15.20
upgrade 1.15.20 active
t "menu 8: upgrade replaces core" "$("$SBCORE_DIR/sing-box" version)" "sing-box version 1.15.20"
t "menu 8: old core backed up, active config retained" "$("$SBCORE_DIR/sing-box.bak" version) $(cat "$SBCORE_DIR/sb.json")" "sing-box version 1.11.0 old-config"
t "menu 8: success message" "$(grep -c '成功升级/切换' "$T/up.out")" "1"
upgrade 1.15.20 active 1.10
t "menu 8: legacy migration uses sb11.json" "$(cat "$SBCORE_DIR/sb.json")" "new-config"
mkpkg 1.15.21 badcheck
upgrade 1.15.21 active
t "menu 8: incompatible config -> core and config untouched" "$("$SBCORE_DIR/sing-box" version) $(cat "$SBCORE_DIR/sb.json") $(wc -l < "$T/restarts" | tr -d ' ')" "sing-box version 1.11.0 old-config 0"
t "menu 8: incompatible message" "$(grep -c '不兼容' "$T/up.out")" "1"
upgrade 1.15.20 failed
t "menu 8: start failure -> old core and config restored" "$("$SBCORE_DIR/sing-box" version) $(cat "$SBCORE_DIR/sb.json") $(wc -l < "$T/restarts" | tr -d ' ')" "sing-box version 1.11.0 old-config 2"
upgrade 1.15.20 "active active activating"
t "menu 8: active then crash-looping -> rolled back" "$("$SBCORE_DIR/sing-box" version) $(grep -c '启动失败，已恢复' "$T/up.out")" "sing-box version 1.11.0 1"
upgrade 1.99.9 active
t "menu 8: missing version -> untouched" "$("$SBCORE_DIR/sing-box" version) $(grep -c '未做任何改动' "$T/up.out")" "sing-box version 1.11.0 1"
t "menu 8: no temp dirs left" "$(ls -A "$SBCORE_DIR" | grep -c '^\.core\.')" "0"

# warpcheck：安装期间已检测过时不再访问网络
curl(){ echo called >> "$T/curl.calls"; }
sbwarpok=1 wgcfv4=on wgcfv6=off; warpcheck
t "warpcheck skipped when already known" "$wgcfv4 $wgcfv6 $([[ -f $T/curl.calls ]] && echo net || echo nonet)" "on off nonet"
sbwarpok=; warpcheck
t "warpcheck queries v4 and v6" "$(wc -l < "$T/curl.calls" | tr -d ' ')" "2"
unset -f curl

echo "FAILS: $fails"
exit $((fails > 0))
