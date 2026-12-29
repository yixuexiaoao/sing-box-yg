#!/bin/bash
# 使用临时目录、固定普通输入和 SSH 桩函数验证管理配置。
cd "$(dirname "$0")/.." || exit 1
set -u
fails=0
check(){ if [[ $2 == "$3" ]]; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
fixture=$(mktemp -d) || exit 1
trap 'rm -rf "$fixture"' EXIT
source <(sed -n '/^gitlabsafe(){/,/^}/p' sb.sh | sed "s#/etc/s-box#$fixture#g")
printf '%s\n' push-token > "$fixture/gitlabtoken.txt"
printf '%s\n' 'https://gitlab.com/api/v4/projects/test/raw?ref=main&private_token=push-token' > "$fixture/sing_box_gitlab.txt"
gitlabsafe
check 'legacy subscription disabled until independent read token is configured' "$([[ -e $fixture/sing_box_gitlab.txt ]] && echo present || echo absent)" absent
printf '%s\n' read-token > "$fixture/gitlabreadtoken.txt"
printf '%s\n' 'https://gitlab.com/api/v4/projects/test/raw?ref=main&private_token=read-token' > "$fixture/sing_box_gitlab.txt"
gitlabsafe
check 'independent read subscription retained' "$([[ -e $fixture/sing_box_gitlab.txt ]] && echo present || echo absent)" present
printf '%s\n' push-token > "$fixture/gitlabreadtoken.txt"
gitlabsafe
check 'same read and push token disables subscription' "$([[ -e $fixture/sing_box_gitlab.txt ]] && echo present || echo absent)" absent
# 安装 WARP：使用合成输入，自动注册用桩函数，IPv6 与 Reserved 执行真实校验。
source <(sed -n '/^sbwarp_reserved(){/,/^}/p;/^sbwarpprompt(){/,/^}/p' sb.sh)
readp(){ IFS= read -r "$2"; }
red(){ printf '%s\n' "$1"; }
yellow(){ printf '%s\n' "$1"; }
green(){ printf '%s\n' "$1"; }
fixture_key=$(printf '%043d=' 0)
warp_attempts=0
warpwg(){
warp_attempts=$((warp_attempts + 1))
[[ ${WARP_TEST_AUTO:-fail} == ok ]] || return 1
pvk=$fixture_key; v6='2001:db8::1'; res='[3,2,1]'
}
WARP_TEST_AUTO=ok sbwarpprompt <<< '' > "$fixture/warp-output" 2>&1
check 'WARP installation defaults to registering a local account' "$? $warp_attempts $v6 $res" '0 1 2001:db8::1 [3,2,1]'
sbwarpprompt <<< "$(printf '%s\n' 2 invalid "$fixture_key" ':::1' '2001:0db8::2/128' '256,1,2' '[1, 2, 3]')" > "$fixture/warp-output" 2>&1
check 'manual WARP installation retries invalid fields and skips registration' "$? $warp_attempts $v6 $res" '0 1 2001:db8::2 [1,2,3]'
check 'manual WARP key is saved without logging it' "$([[ $pvk == "$fixture_key" ]] && ! grep -Fq -- "$fixture_key" "$fixture/warp-output" && echo ok)" ok
sbwarpprompt <<< "$(printf '%s\n' 1 2 "$fixture_key" '2001:db8::3')"$'\n' > "$fixture/warp-output" 2>&1
check 'failed automatic registration permits manual input with default Reserved' "$? $warp_attempts $v6 $res" '0 2 2001:db8::3 [0,0,0]'
sbwarpprompt <<< '0' > "$fixture/warp-output" 2>&1
check 'cancelling the WARP step preserves prior values' "$? $warp_attempts $v6 $res" '1 2 2001:db8::3 [0,0,0]'
jq(){
case "$*" in
 *'-ce'*) printf '%s\n' '{"fixture":true}' ;;
 *'.RES'*) printf '%s\n' "${RESET_TEST:-n}" ;;
 *'.REP'*) echo n ;;
 *'.SSH_USER'*) echo fixture-user ;;
 *'.SSH_PASS'*) echo fixture-password ;;
 *'.HOST'*) echo fixture.invalid ;;
 *) echo '' ;;
esac
}
curl(){ echo unexpected-network-call >&2; return 99; }
sshpass(){
if [[ $* == *'bash -s'* ]]; then cat >/dev/null; return "${DEPLOY_TEST:-0}"; fi
return "${LOGIN_TEST:-0}"
}
export -f jq curl sshpass
ACCOUNTS='[{"fixture":true}]' LOGIN_TEST=0 bash kp.sh > "$fixture/result" 2>&1
check 'existing dependencies allow non-root successful check' "$?" 0
ACCOUNTS='[{"fixture":true}]' LOGIN_TEST=1 bash kp.sh > "$fixture/result" 2>&1
check 'SSH failure returns nonzero' "$?" 1
ACCOUNTS='[{"fixture":true}]' LOGIN_TEST=0 RESET_TEST=y DEPLOY_TEST=1 bash kp.sh > "$fixture/result" 2>&1
check 'deployment failure returns nonzero' "$?" 1
ACCOUNTS='[{"fixture":true}]' LOGIN_TEST=0 RESET_TEST=y DEPLOY_TEST=0 bash kp.sh > "$fixture/result" 2>&1
check 'deployment completion returns success' "$?" 0
check 'fixture password omitted from output' "$(grep -c fixture-password "$fixture/result" || true)" 0
check 'rotation cron delegates to agent' "$(grep -c 'python3 /etc/s-box/sbagent.py rotate; else' sb.sh)" 1
# 部署 helper 在本机临时目录检查普通 app.js，并通过桩函数记录重启。
servnode(){ echo node; }
source <(sed -n '/^servwebinstall(){/,/^}/p' serv00.sh | sed 's/\$HOME/\$fixture_home/g')
fixture_home="$fixture/home"
keep_path="$fixture_home/nodeapp"
mkdir -p "$keep_path"
printf 'const previous = true;\n' > "$keep_path/app.js"
printf 'const current = true;\n' > "$fixture/app.js"
SBYG_SOURCE=https://fixture.invalid
curl(){
local output
[[ ${APP_DOWNLOAD_FAIL:-0} == 0 ]] || return 1
while [[ $# -gt 0 ]]; do
if [[ $1 == -o ]]; then output=$2; shift; fi
shift
done
cp "$fixture/app.js" "$output"
}
devil(){ printf '%s\n' "$*" >> "$fixture/restarts"; }
snb=fixture
USERNAME=fixture
servwebinstall
check 'normal app deployment succeeds' "$? $(grep -c current "$keep_path/app.js")" '0 1'
check 'changed existing app restarts Node website' "$(wc -l < "$fixture/restarts" | tr -d ' ')" 1
check 'management token is independent random hex' "$(grep -Ec '^[a-f0-9]{64}$' "$fixture_home/.sbyg-admin-token")" 1
servwebinstall
check 'unchanged app avoids duplicate website restart' "$(wc -l < "$fixture/restarts" | tr -d ' ')" 1
APP_DOWNLOAD_FAIL=1 servwebinstall
check 'failed app download preserves installed version' "$? $(grep -c current "$keep_path/app.js")" '1 1'
# 本地订阅保留可用的单段字符，拒绝点目录和目录分隔符。
source <(sed -n '/^sbsubtokenok(){/,/^}/p;/^sbportok(){/,/^}/p' sb.sh)
for value in 'fixture-uuid' '中文订阅' 'a_b.~!$&()+,;=:@' '-fixture'; do
sbsubtokenok "$value"
check "subscription accepts ordinary single component [$value]" "$?" 0
done
for value in '' '.' '..' 'nested/fixture' 'nested\fixture' $'line\nfixture'; do
sbsubtokenok "$value"
check 'subscription rejects invalid directory component' "$?" 1
done
mkdir -p "$fixture/subconfig" "$fixture/websbox/previous" "$fixture/outside" "$fixture/local.d"
for subfile in clmi.yaml sbox.json jhsub.txt; do printf 'fixture\n' > "$fixture/subconfig/$subfile"; done
source <(sed -n '/^ipsub(){/,/^vmesscfadd(){/ { /^vmesscfadd(){/d; p; }' sb.sh | sed "s#/etc/s-box#$fixture/subconfig#g;s#/root/websbox#$fixture/websbox#g;s#/etc/local.d#$fixture/local.d#g")
green(){ :; }; red(){ :; }; yellow(){ :; }; sleep(){ :; }; pgrep(){ return 1; }
readp(){
if [[ $1 == *'请选择'* ]]; then
printf -v "$2" '%s' "${SUB_MENU:-2}"
elif [[ $1 == *'端口'* ]]; then
printf -v "$2" '%s' "${PORT_INPUT:-18080}"
else
printf -v "$2" '%s' "$TOKEN_INPUT"
fi
}
busybox(){ :; }; busybox-extras(){ :; }; crontab(){ :; }; rc-update(){ :; }; sbshare(){ :; }; sb(){ :; }
sbcron="$fixture/cron"
printf 'previous\n' > "$fixture/subconfig/subtoken.log"
TOKEN_INPUT='nested/fixture' ipsub >/dev/null 2>&1
check 'invalid new subscription preserves saved token and old directory' "$? $(cat "$fixture/subconfig/subtoken.log") $([[ -d $fixture/websbox/previous ]] && echo present)" '1 previous present'
printf 'occupied\n' > "$fixture/websbox/occupied"
TOKEN_INPUT=occupied ipsub >/dev/null 2>&1
check 'occupied new path preserves saved token and old directory' "$? $(cat "$fixture/subconfig/subtoken.log") $([[ -d $fixture/websbox/previous ]] && echo present)" '1 previous present'
sb_share_json(){ printf '{"inbounds":[]}\n'; }
jq(){ return 1; }
TOKEN_INPUT='' ipsub >/dev/null 2>&1
check 'missing UUID refuses default subscription before clearing old path' "$? $(cat "$fixture/subconfig/subtoken.log") $([[ -d $fixture/websbox/previous ]] && echo present)" '1 previous present'
printf '../outside\n' > "$fixture/subconfig/subtoken.log"
TOKEN_INPUT='普通订阅&v=1' ipsub >/dev/null 2>&1
check 'invalid legacy token refuses rotation without deleting outside directory' "$? $(cat "$fixture/subconfig/subtoken.log") $([[ -d $fixture/outside ]] && echo present)" '1 ../outside present'
printf 'previous\n' > "$fixture/subconfig/subtoken.log"
printf 'private fixture\n' > "$fixture/websbox/previous/retained"
mv(){
if [[ ${TOKEN_SAVE_FAIL:-0} == 1 && ${@: -1} == "$fixture/subconfig/subtoken.log" ]]; then return 1; fi
command mv "$@"
}
TOKEN_INPUT='普通订阅&v=1' TOKEN_SAVE_FAIL=1 ipsub >/dev/null 2>&1
check 'failed token publication restores previous directory and configuration' "$? $(cat "$fixture/subconfig/subtoken.log") $(cat "$fixture/websbox/previous/retained") $([[ -e $fixture/websbox/'普通订阅&v=1' ]] && echo present || echo absent)" '1 previous private fixture absent'
check 'failed token publication removes staged token file' "$(find "$fixture/subconfig" -name '.subtoken.*' | wc -l | tr -d ' ')" 0
mkdir "$fixture/websbox/occupied-directory"
TOKEN_INPUT=occupied-directory ipsub >/dev/null 2>&1
check 'occupied new directory preserves previous subscription' "$? $(cat "$fixture/subconfig/subtoken.log") $(cat "$fixture/websbox/previous/retained")" '1 previous private fixture'
TOKEN_INPUT='普通订阅&v=1' ipsub >/dev/null 2>&1
check 'ordinary subscription creates its links and removes old directory' "$? $([[ -e $fixture/websbox/'普通订阅&v=1'/sbox.json ]] && echo present) $([[ -d $fixture/websbox/previous ]] && echo present || echo absent)" '0 present absent'
check 'successful rotation retains existing subscription contents' "$(cat "$fixture/websbox/普通订阅&v=1/retained")" 'private fixture'
TOKEN_INPUT='普通订阅&v=1' ipsub >/dev/null 2>&1
check 'same token keeps existing directory contents' "$? $(cat "$fixture/websbox/普通订阅&v=1/retained")" '0 private fixture'
printf 'occupied\n' > "$fixture/subconfig/subtoken.log"
TOKEN_INPUT=another ipsub >/dev/null 2>&1
check 'saved ordinary file refuses token rotation' "$? $(cat "$fixture/subconfig/subtoken.log") $([[ -f $fixture/websbox/occupied ]] && echo present)" '1 occupied present'
unset -f mv
link_name=linked
ln -s "$fixture/outside" "$fixture/websbox/$link_name"
if [[ ! -L $fixture/websbox/$link_name && ${OSTYPE:-} == msys* ]]; then
# Git Bash 默认会复制目录，改用无需管理员权限的 Windows 目录联接。
link_name=linked-junction
node -e 'require("node:fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$(cygpath -w "$fixture/outside")" "$(cygpath -w "$fixture/websbox/$link_name")"
fi
if [[ -L $fixture/websbox/$link_name ]]; then
printf '%s\n' "$link_name" > "$fixture/subconfig/subtoken.log"
SUB_MENU=3 ipsub >/dev/null 2>&1
check 'saved subscription symlink is refused before link creation' "$? $([[ -e $fixture/outside/sbox.json ]] && echo present || echo absent)" '1 absent'
check 'symlink startup check passes through validated menu port input' "$(cat "$fixture/subconfig/subport.log")" 18080
else
echo 'SKIP native symlink check unavailable in this environment'
fi
printf '../outside\n' > "$fixture/subconfig/subtoken.log"
(SUB_MENU=4 ipsub) >/dev/null 2>&1
check 'uninstall clears invalid token and preserves outside directory' "$? $([[ -e $fixture/subconfig/subtoken.log || -e $fixture/websbox ]] && echo present || echo absent) $([[ -d $fixture/outside ]] && echo present)" '0 absent present'
TOKEN_INPUT=reinstalled ipsub >/dev/null 2>&1
check 'clean reinstall succeeds after invalid legacy token removal' "$? $(cat "$fixture/subconfig/subtoken.log")" '0 reinstalled'
apk(){ :; }
TOKEN_INPUT=alpine-fixture ipsub >/dev/null 2>&1
check 'Alpine subscription startup is written inside fixture' "$? $([[ -f $fixture/local.d/alpinesub.start ]] && echo present)" '0 present'
(SUB_MENU=4 ipsub) >/dev/null 2>&1
check 'Alpine uninstall removes fixture startup script' "$? $([[ -e $fixture/local.d/alpinesub.start ]] && echo present || echo absent)" '0 absent'
unset -f apk
# URL 输出将目录名交给 jq 编码，编码失败时不展示不完整的链接。
show_subscription_urls(){
source <(sed -n '/^if \[ -s \/etc\/s-box\/subport.log \]; then/,/^if \[ "\$argoym" = "已开启" \]; then/ { /^if \[ "\$argoym" = "已开启" \]; then/d; p; }' sb.sh | sed "s#/etc/s-box#$fixture/subconfig#g")
}
printf '18080\n' > "$fixture/subconfig/subport.log"
printf 'fixture.invalid\n' > "$fixture/subconfig/server_ip.log"
printf '订阅 #?%%\n' > "$fixture/subconfig/subtoken.log"
ps(){ printf 'fixture 18080\n'; }
jq(){
[[ $* == '-sRr @uri' && $(cat) == '订阅 #?%' ]] || return 1
printf '%%E8%%AE%%A2%%E9%%98%%85%%20%%23%%3F%%25\n'
return "${URI_FAIL:-0}"
}
url_output=$(show_subscription_urls)
check 'subscription output uses encoded directory segment for every link' "$(grep -c 'http://fixture.invalid:18080/%E8%AE%A2%E9%98%85%20%23%3F%25/' <<< "$url_output")" 3
url_output=$(URI_FAIL=1 show_subscription_urls)
check 'failed URI encoding omits incomplete subscription URLs' "$url_output" ''
unset -f ps
# Serv00 脚本更新的失败、语法校验和重试均只使用临时文件。
source <(sed -n '/^servscriptupdate(){/,/^}/p' serv00.sh)
curl(){
local output
while [[ $# -gt 0 ]]; do
if [[ $1 == -o ]]; then output=$2; shift; fi
shift
done
printf '%s\n' "${SCRIPT_CONTENT:-}" > "$output"
return "${SCRIPT_FAIL:-0}"
}
printf '#!/bin/bash\necho previous\n' > "$fixture/serv-script"
mkdir "$fixture/script-directory"
SCRIPT_CONTENT=$'#!/bin/bash\necho updated' servscriptupdate https://fixture.invalid/script "$fixture/script-directory"
check 'Serv00 update refuses directory target before staging' "$? $(find "$fixture/script-directory" -mindepth 1 | wc -l | tr -d ' ')" '1 0'
SCRIPT_CONTENT=$'#!/bin/bash\necho partial' SCRIPT_FAIL=22 servscriptupdate https://fixture.invalid/script "$fixture/serv-script"
check 'partial script download preserves installed file' "$? $(bash "$fixture/serv-script")" '1 previous'
SCRIPT_CONTENT=$'#!/bin/bash\nif then' servscriptupdate https://fixture.invalid/script "$fixture/serv-script" 2>/dev/null
check 'invalid shell syntax preserves installed file' "$? $(bash "$fixture/serv-script")" '1 previous'
SCRIPT_CONTENT=$'echo missing-shebang' servscriptupdate https://fixture.invalid/script "$fixture/serv-script"
check 'unexpected shell download preserves installed file' "$? $(bash "$fixture/serv-script")" '1 previous'
SCRIPT_CONTENT=$'#!/bin/bash\necho updated' servscriptupdate https://fixture.invalid/script "$fixture/serv-script"
check 'retry with validated script succeeds' "$? $(bash "$fixture/serv-script")" '0 updated'
check 'Serv00 script update cleans temporary files' "$(find "$fixture" -name '.serv-script.*' | wc -l | tr -d ' ')" 0
# Python 下载校验只解析 AST，不执行下载内容。
source <(sed -n '/^sbupdate_agent(){/,/^}/p' sb.sh)
python3(){ python "$@"; }
curl(){
local output
while [[ $# -gt 0 ]]; do
if [[ $1 == -o ]]; then output=$2; shift; fi
shift
done
cp "$fixture/download.py" "$output" && echo 200
}
printf 'VERSION = "fixture-old"\ndef main():\n    pass\n' > "$fixture/agent.py"
printf 'VERSION = "9.9.9" # fixture-new\ndef serve(): pass\ndef main():\n    pass\n' > "$fixture/download.py"
sbupdate_agent https://fixture.invalid/agent.py "$fixture/agent.py"
check 'valid agent syntax replaces existing file' "$? $(grep -c fixture-new "$fixture/agent.py")" '0 1'
printf 'VERSION = "fixture"\ndef main(:\n' > "$fixture/download.py"
sbupdate_agent https://fixture.invalid/agent.py "$fixture/agent.py"
check 'invalid download preserves previous agent' "$? $(grep -c fixture-new "$fixture/agent.py")" '1 1'
# 两个生产文件在各自目标目录暂存，全部校验通过后才发布。
mkdir -p "$fixture/bin" "$fixture/etc"
source <(sed -n '/^sbupdate_script(){/,/^}/p;/^sbagentrestart(){/,/^}/p' sb.sh)
source <(sed -n '/^lnsb(){/,/^}/p' sb.sh | sed "s#/usr/bin#$fixture/bin#g;s#/etc/s-box#$fixture/etc#g")
red(){ echo "$1"; }
sbrepo=https://fixture.invalid
curl(){
local output url
while [[ $# -gt 0 ]]; do
if [[ $1 == -o ]]; then output=$2; shift; else url=$1; fi
shift
done
case "$url" in
*/sb.sh) cp "$fixture/new-script" "$output" ;;
*/sbagent.py)
[[ ${PAIR_AGENT_DOWNLOAD_FAIL:-0} == 0 ]] || return 22
cp "$fixture/new-agent" "$output" ;;
*) return 22 ;;
esac
echo "${PAIR_STATUS:-200}"
}
systemctl(){
case "$1" in
is-active) [[ ${PAIR_SERVICE_ACTIVE:-1} == 1 ]] ;;
restart) echo restart >> "$fixture/service-restarts"; return "${PAIR_RESTART_FAIL:-0}" ;;
*) return 1 ;;
esac
}
mv(){
local source=${@: -2:1} destination=${@: -1}
# 模拟目标处于不同挂载点，拒绝跨目录 rename。
[[ ${source%/*} == "${destination%/*}" ]] || return 73
if [[ ${PAIR_SCRIPT_PUBLISH_FAIL:-0} == 1 && $destination == "$fixture/bin/sb" && $source == *'/.sb-stage.'* ]]; then
return 1
fi
command mv "$@"
}
printf '#!/bin/bash\necho old\n' > "$fixture/bin/sb"
printf 'VERSION = "old"\ndef main():\n    pass\n' > "$fixture/etc/sbagent.py"
printf '#!/bin/bash\necho new\n' > "$fixture/new-script"
printf 'VERSION = "new"\ndef main(:\n' > "$fixture/new-agent"
lnsb >/dev/null
check 'invalid second download preserves both installed files' "$? $(bash "$fixture/bin/sb") $(grep -c old "$fixture/etc/sbagent.py")" '1 old 1'
PAIR_AGENT_DOWNLOAD_FAIL=1 lnsb >/dev/null
check 'second download failure preserves installed script' "$? $(bash "$fixture/bin/sb")" '1 old'
printf 'VERSION = "9.9.9" # new\ndef serve(): pass\ndef main():\n    pass\n' > "$fixture/new-agent"
PAIR_STATUS=206 lnsb >/dev/null
check 'partial download preserves both installed files' "$? $(bash "$fixture/bin/sb") $(grep -c old "$fixture/etc/sbagent.py")" '1 old 1'
PAIR_SCRIPT_PUBLISH_FAIL=1 lnsb >/dev/null
check 'script publication failure restores already published agent' "$? $(bash "$fixture/bin/sb") $(grep -c old "$fixture/etc/sbagent.py")" '1 old 1'
PAIR_RESTART_FAIL=1 lnsb >/dev/null
check 'restart failure returns error and restores both files' "$? $(bash "$fixture/bin/sb") $(grep -c old "$fixture/etc/sbagent.py")" '1 old 1'
lnsb >/dev/null
check 'validated script and agent publish together' "$? $(bash "$fixture/bin/sb") $(grep -c new "$fixture/etc/sbagent.py")" '0 new 1'
check 'successful pair update leaves no staging or backup files' "$(find "$fixture/bin" "$fixture/etc" -name '.*' -type f | wc -l | tr -d ' ')" 0
rm -f "$fixture/bin/sb" "$fixture/etc/sbagent.py"
PAIR_RESTART_FAIL=1 lnsb >/dev/null
check 'failed first installation removes newly published files' "$? $([[ -e $fixture/bin/sb || -e $fixture/etc/sbagent.py ]] && echo present || echo absent)" '1 absent'
PAIR_SERVICE_ACTIVE=0 lnsb >/dev/null
check 'first installation with stopped agent succeeds' "$? $(bash "$fixture/bin/sb") $(grep -c new "$fixture/etc/sbagent.py")" '0 new 1'
rm -f "$fixture/etc/sbagent.py"
rmdir "$fixture/etc"
lnsb >/dev/null
check 'script-only installation works without agent directory' "$? $(bash "$fixture/bin/sb")" '0 new'
echo "FAILS: $fails"
exit $((fails > 0))
