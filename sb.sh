#!/bin/bash
export LANG=en_US.UTF-8
# 修改 crontab 用的临时文件：随机文件名，避免固定路径 /tmp/crontab.tmp 被本地用户预先放置符号链接
sbcron=$(mktemp /tmp/sbcron.XXXXXXXX 2>/dev/null || mktemp) || { echo "无法创建安全临时文件" >&2; exit 1; }
sbpre= sbv46d= sbv46p=
trap 'rm -f "$sbcron"' EXIT
# 返回主菜单：用新脚本替换当前进程（而不是启动子进程）。
# 原先 `sb` 会启动一个子进程，在主菜单按 0 退出后又回到父进程，继续执行调用处后面的代码（如「按回车键返回」）
sb(){
rm -f "$sbcron"; [[ -n $sbpre ]] && rm -rf "$sbpre"
if [[ -f /usr/bin/sb ]]; then exec bash /usr/bin/sb; elif [[ -f $0 ]]; then exec bash "$0"; fi
exit 0
}
red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
blue='\033[0;36m'
bblue='\033[0;34m'
plain='\033[0m'
red(){ echo -e "\033[31m\033[01m$1\033[0m";}
green(){ echo -e "\033[32m\033[01m$1\033[0m";}
yellow(){ echo -e "\033[33m\033[01m$1\033[0m";}
blue(){ echo -e "\033[36m\033[01m$1\033[0m";}
white(){ echo -e "\033[37m\033[01m$1\033[0m";}
readp(){ read -p "$(yellow "$1")" "$2"; local __sbrc=$?; [[ -n $2 ]] && sbclean "$2"; return $__sbrc;}
# 终端退格键发送 ^? 或 ^H 时若未被终端驱动处理，会以控制字符形式进入变量（如端口变成 "2345\x7f6"，导致配置无法解析）
# 局部变量使用不常见的名字，避免与调用方传入的变量同名时写进局部变量
sbclean(){
local __sbv="${!1}" __sbo="" __sbc __sbi
for ((__sbi=0; __sbi<${#__sbv}; __sbi++)); do
__sbc="${__sbv:__sbi:1}"
case "$__sbc" in
$'\x7f'|$'\b') __sbo="${__sbo%?}";;
[[:cntrl:]]) ;;
*) __sbo+="$__sbc";;
esac
done
printf -v "$1" '%s' "$__sbo"
}
sbsleep(){ [ -t 1 ] && sleep "$1"; return 0;}
[[ $EUID -ne 0 ]] && yellow "请以root模式运行脚本" && exit
#[[ -e /etc/hosts ]] && grep -qE '^ *172.65.251.78 gitlab.com' /etc/hosts || echo -e '\n172.65.251.78 gitlab.com' >> /etc/hosts
if [[ -f /etc/redhat-release ]]; then
release="Centos"
elif cat /etc/issue | grep -q -E -i "alpine"; then
release="alpine"
elif cat /etc/issue | grep -q -E -i "debian"; then
release="Debian"
elif cat /etc/issue | grep -q -E -i "ubuntu"; then
release="Ubuntu"
elif cat /etc/issue | grep -q -E -i "centos|red hat|redhat"; then
release="Centos"
elif cat /proc/version | grep -q -E -i "debian"; then
release="Debian"
elif cat /proc/version | grep -q -E -i "ubuntu"; then
release="Ubuntu"
elif cat /proc/version | grep -q -E -i "centos|red hat|redhat"; then
release="Centos"
else 
red "脚本不支持当前的系统，请选择使用Ubuntu,Debian,Centos系统。" && exit
fi
export sbfiles="/etc/s-box/sb10.json /etc/s-box/sb11.json /etc/s-box/sb.json"
export sbrepo="https://raw.githubusercontent.com/yixuexiaoao/sing-box-yg/main"
export sbnh=$(/etc/s-box/sing-box version 2>/dev/null | awk '/version/{print $NF}' 2>/dev/null | cut -d '.' -f 1,2)
vsid=$(grep -i version_id /etc/os-release | cut -d \" -f2 | cut -d . -f1)
op=$(cat /etc/redhat-release 2>/dev/null || cat /etc/os-release 2>/dev/null | grep -i pretty_name | cut -d \" -f2)
#if [[ $(echo "$op" | grep -i -E "arch|alpine") ]]; then
if [[ $(echo "$op" | grep -i -E "arch") ]]; then
red "脚本不支持当前的 $op 系统，请选择使用Ubuntu,Debian,Centos系统。" && exit
fi
version=$(uname -r | cut -d "-" -f1)
[[ -z $(systemd-detect-virt 2>/dev/null) ]] && vi=$(virt-what 2>/dev/null) || vi=$(systemd-detect-virt 2>/dev/null)
case $(uname -m) in
armv7l) cpu=armv7;;
aarch64) cpu=arm64;;
x86_64) cpu=amd64;;
*) red "目前脚本不支持$(uname -m)架构" && exit;;
esac
if [[ -n $(sysctl net.ipv4.tcp_congestion_control 2>/dev/null | awk -F ' ' '{print $3}') ]]; then
bbr=`sysctl net.ipv4.tcp_congestion_control | awk -F ' ' '{print $3}'`
elif [[ -n $(ping 10.0.0.2 -c 2 -W 1 2>/dev/null | grep ttl) ]]; then
bbr="Openvz版bbr-plus"
else
bbr="Openvz/Lxc"
fi
hostname=$(hostname)

# 依赖安装标记：原先写在当前目录（相对路径），在其它目录运行 sb 会重新执行 apt update / 安装全部依赖
SBDEPS=/root/sbyg_update
[[ -f sbyg_update && ! -f $SBDEPS ]] && touch $SBDEPS 2>/dev/null
if [ ! -f $SBDEPS ]; then
green "首次安装Sing-box-yg脚本必要的依赖……"
if command -v apk >/dev/null 2>&1; then
apk update
apk add bash libc6-compat jq openssl procps busybox-extras iproute2 iputils coreutils expect git socat iptables grep tar tzdata util-linux
apk add virt-what
else
if [[ $release = Centos && ${vsid} =~ 8 ]]; then
cd /etc/yum.repos.d/ && mkdir backup && mv *repo backup/ 
curl -o /etc/yum.repos.d/CentOS-Base.repo http://mirrors.aliyun.com/repo/Centos-8.repo
sed -i -e "s|mirrors.cloud.aliyuncs.com|mirrors.aliyun.com|g " /etc/yum.repos.d/CentOS-*
sed -i -e "s|releasever|releasever-stream|g" /etc/yum.repos.d/CentOS-*
yum clean all && yum makecache
cd
fi
if [ -x "$(command -v apt-get)" ]; then
apt update -y
apt install jq cron socat busybox iptables-persistent coreutils util-linux -y
elif [ -x "$(command -v yum)" ]; then
# 只刷新软件源缓存（原先 yum/dnf update -y 会升级整个系统，首次运行要等很久）
yum makecache -y && yum install epel-release -y
yum install jq socat busybox coreutils util-linux -y
elif [ -x "$(command -v dnf)" ]; then
dnf makecache -y
dnf install jq socat busybox coreutils util-linux -y
fi
if [ -x "$(command -v yum)" ] || [ -x "$(command -v dnf)" ]; then
if [ -x "$(command -v yum)" ]; then
yum install -y cronie iptables-services
elif [ -x "$(command -v dnf)" ]; then
dnf install -y cronie iptables-services
fi
systemctl enable iptables >/dev/null 2>&1
systemctl start iptables >/dev/null 2>&1
fi
if [[ -z $vi ]]; then
apt install iputils-ping iproute2 systemctl -y
fi

# 缺少的软件包一次安装（原先逐个调用包管理器）；整体失败时（某个包名在该系统不存在）再逐个安装
packages=("curl" "openssl" "iptables" "tar" "expect" "wget" "xxd" "python3" "qrencode" "git")
missing=()
for package in "${packages[@]}"; do
command -v "$package" &> /dev/null || missing+=("$package")
done
if [[ ${#missing[@]} -gt 0 ]]; then
if [ -x "$(command -v apt-get)" ]; then pm=apt-get
elif [ -x "$(command -v yum)" ]; then pm=yum
elif [ -x "$(command -v dnf)" ]; then pm=dnf
else pm=
fi
if [[ -n $pm ]] && ! $pm install -y "${missing[@]}"; then
for package in "${missing[@]}"; do $pm install -y "$package"; done
fi
fi
fi
touch $SBDEPS
fi

if [[ $vi = openvz ]]; then
TUN=$(cat /dev/net/tun 2>&1)
if [[ ! $TUN =~ 'in bad state' ]] && [[ ! $TUN =~ '处于错误状态' ]] && [[ ! $TUN =~ 'Die Dateizugriffsnummer ist in schlechter Verfassung' ]]; then 
red "检测到未开启TUN，现尝试添加TUN支持" && sleep 4
cd /dev && mkdir net && mknod net/tun c 10 200 && chmod 0666 net/tun
TUN=$(cat /dev/net/tun 2>&1)
if [[ ! $TUN =~ 'in bad state' ]] && [[ ! $TUN =~ '处于错误状态' ]] && [[ ! $TUN =~ 'Die Dateizugriffsnummer ist in schlechter Verfassung' ]]; then 
green "添加TUN支持失败，建议与VPS厂商沟通或后台设置开启" && exit
else
echo '#!/bin/bash' > /root/tun.sh && echo 'cd /dev && mkdir net && mknod net/tun c 10 200 && chmod 0666 net/tun' >> /root/tun.sh && chmod +x /root/tun.sh
grep -qE "^ *@reboot root bash /root/tun.sh >/dev/null 2>&1" /etc/crontab || echo "@reboot root bash /root/tun.sh >/dev/null 2>&1" >> /etc/crontab
green "TUN守护功能已启动"
fi
fi
fi
# 本机公网IP：依次尝试，取第一个格式正确的结果
#   1. Cloudflare trace（直接访问IP地址，不依赖DNS） 2. 多个公共IP服务
#   3. 云服务器元数据（谷歌云/AWS/Azure 的网卡上只有内网IP，公网IP由云平台NAT映射，只能从元数据取得）
#   4. 网卡上的公网地址
sbisip4(){ [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && ! [[ $1 =~ ^(10|127|169\.254|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\. ]]; }
sbisip6(){ [[ $1 =~ ^[0-9a-fA-F:]+$ && $1 == *:*:* ]] && ! [[ ${1,,} =~ ^(fe80|fc|fd|::1$) ]]; }
sbpubip(){
local f=$1 v u
local chk=sbisip$f
v=$(curl -s${f}m4 "$([[ $f == 4 ]] && echo https://1.1.1.1 || echo 'https://[2606:4700:4700::1111]')/cdn-cgi/trace" 2>/dev/null | sed -n 's/^ip=//p')
$chk "$v" && { echo "$v"; return 0; }
for u in icanhazip.com api64.ipify.org ifconfig.me ip.sb; do
v=$(curl -s${f}m4 "https://$u" 2>/dev/null | tr -d ' \r\n')
$chk "$v" && { echo "$v"; return 0; }
done
if [[ $f == 4 ]]; then
v=$(curl -sm2 -H 'Metadata-Flavor: Google' http://169.254.169.254/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip 2>/dev/null)
$chk "$v" && { echo "$v"; return 0; }
u=$(curl -sm2 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token 2>/dev/null)
v=$(curl -sm2 ${u:+-H "X-aws-ec2-metadata-token: $u"} http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null)
$chk "$v" && { echo "$v"; return 0; }
v=$(curl -sm2 -H 'Metadata: true' 'http://169.254.169.254/metadata/instance/network/interface/0/ipv4/ipAddress/0/publicIpAddress?api-version=2021-02-01&format=text' 2>/dev/null)
$chk "$v" && { echo "$v"; return 0; }
else
v=$(curl -sm2 -H 'Metadata-Flavor: Google' http://169.254.169.254/computeMetadata/v1/instance/network-interfaces/0/ipv6s 2>/dev/null | head -n1 | cut -d/ -f1)
$chk "$v" && { echo "$v"; return 0; }
fi
for v in $(ip -$f -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1); do
$chk "$v" && { echo "$v"; return 0; }
done
return 1
}
# 云平台（用于提示在哪里放行端口）
sbcloud(){
[[ $vi == google ]] || curl -sfm2 -o /dev/null -H 'Metadata-Flavor: Google' http://169.254.169.254/computeMetadata/v1/ 2>/dev/null && { echo google; return; }
[[ $vi == amazon ]] && { echo aws; return; }
[[ $vi == microsoft ]] && { echo azure; return; }
echo other
}
# 本机IP/地区的4个查询并行执行；v4v6_start 可提前在后台启动，v4v6_collect 取结果
v4v6_start(){
sbv46d=$(mktemp -d 2>/dev/null) || { echo "无法创建 IP 查询临时目录" >&2; return 1; }
sbpubip 4 > "$sbv46d/v4" 2>/dev/null & sbv46p="$!"
sbpubip 6 > "$sbv46d/v6" 2>/dev/null & sbv46p="$sbv46p $!"
curl -s4m5 https://ip.fm > "$sbv46d/d4" 2>/dev/null & sbv46p="$sbv46p $!"
curl -s6m5 https://ip.fm > "$sbv46d/d6" 2>/dev/null & sbv46p="$sbv46p $!"
}
v4v6_collect(){
[[ -n $sbv46d ]] || v4v6_start || return 1
wait $sbv46p 2>/dev/null
v4=$(cat "$sbv46d/v4" 2>/dev/null)
v6=$(cat "$sbv46d/v6" 2>/dev/null)
v4dq=$(sed -n 's/.*Location: //p' "$sbv46d/d4" 2>/dev/null)
v6dq=$(sed -n 's/.*Location: //p' "$sbv46d/d6" 2>/dev/null)
rm -rf "$sbv46d"
sbv46d= sbv46p=
v4v6done=1
}
v4v6(){
v4v6_start || return 1
v4v6_collect
}
# IPv4/IPv6 两个查询同时进行（原先依次最多各等5秒）；安装过程中已检测过时（sbwarpok）不再重复
warpcheck(){
[[ -n $sbwarpok ]] && return 0
local f
f=$(mktemp 2>/dev/null) || { echo "无法创建 WARP 查询临时文件" >&2; return 1; }
curl -s6m5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | grep warp | cut -d= -f2 > "$f" &
wgcfv4=$(curl -s4m5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null | grep warp | cut -d= -f2)
wait $! 2>/dev/null
wgcfv6=$(cat "$f" 2>/dev/null)
rm -f "$f"
}

# ---------------------------------------------------------------- 系统 DNS（纯IPv6 VPS 的 NAT64/DNS64）
# 原逻辑：只要 `curl -4 icanhazip.com` 没有返回（这个请求本身依赖DNS，网络抖动/DNS暂时故障也会失败），
# 就把 /etc/resolv.conf 覆盖为两个仅IPv6的 NAT64 DNS，且不备份。IPv4 VPS 上一旦误判，所有域名都无法解析，
# 之后再运行脚本又因解析失败继续误判，无法自行恢复。现在：
#   1. 判断网络栈不依赖DNS：看默认路由，并直接访问IP地址；只有「没有可用IPv4、IPv6可用」才算纯IPv6
#   2. 纯IPv6时先看现有DNS能否访问仅IPv4的域名（github.com），能则不修改
#   3. 修改前备份；NAT64 DNS 放前面并保留原有的IPv6 DNS作为后备；修改后实测，不通则恢复备份
#   4. 有IPv4却发现 resolv.conf 是本脚本（或旧版本）写入的仅NAT64 DNS 时自动恢复；卸载时恢复
SBRESOLV=${SBRESOLV:-/etc/resolv.conf}
SBDNS_BAK="$SBRESOLV.sbyg.bak"
SBDNS_MARK="# sing-box-yg: NAT64 DNS (backup: $SBDNS_BAK)"
SBDNS_NAT64="2a00:1098:2b::1 2a00:1098:2c::1 2a01:4f8:c2c:123f::1"
sbnet4(){
ip -4 route show default 2>/dev/null | grep -q . || return 1
curl -s4m5 -o /dev/null https://1.1.1.1/cdn-cgi/trace 2>/dev/null || curl -s4m5 -o /dev/null --resolve dns.quad9.net:443:9.9.9.9 https://dns.quad9.net/dns-query 2>/dev/null || curl -s4m5 -o /dev/null https://icanhazip.com 2>/dev/null
}
sbnet6(){
curl -s6m5 -o /dev/null "https://[2606:4700:4700::1111]/cdn-cgi/trace" 2>/dev/null || curl -s6m5 -o /dev/null --resolve 'dns.quad9.net:443:[2620:fe::fe]' https://dns.quad9.net/dns-query 2>/dev/null
}
# 只含 NAT64 DNS 的 resolv.conf（本脚本写入，或旧版本写入的两行）
sbdns_isnat64(){
[[ -f $SBRESOLV ]] || return 1
grep -qF "$SBDNS_MARK" $SBRESOLV && return 0
local ns x; ns=$(awk '$1=="nameserver"{print $2}' $SBRESOLV)
[[ -n $ns ]] || return 1
for x in $ns; do [[ " $SBDNS_NAT64 " == *" $x "* ]] || return 1; done
}
sbdns_restore(){
sbdns_isnat64 || return 0
if [[ -L $SBDNS_BAK.link ]]; then
rm -f $SBRESOLV && cp -P "$SBDNS_BAK.link" $SBRESOLV
elif [[ -s $SBDNS_BAK ]]; then
cat "$SBDNS_BAK" > $SBRESOLV
else
# 旧版本覆盖时没有备份：改为公共DNS（IPv4 + IPv6）
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\nnameserver 2606:4700:4700::1111\n' > $SBRESOLV
fi
rm -f "$SBDNS_BAK" "$SBDNS_BAK.link"
yellow "已恢复系统DNS（$SBRESOLV）"
}
sbdns_nat64(){
# 现有DNS已能访问仅IPv4的站点（服务商自带DNS64等），不做修改
curl -s6m8 -o /dev/null https://github.com 2>/dev/null && return 0
if [[ ! -e $SBDNS_BAK && ! -L $SBDNS_BAK.link ]]; then
if [[ -L $SBRESOLV ]]; then cp -P $SBRESOLV "$SBDNS_BAK.link"; else cp -f $SBRESOLV "$SBDNS_BAK" 2>/dev/null; fi
fi
local old x new
old=$(awk '$1=="nameserver" && $2 ~ /:/ {print $2}' $SBRESOLV 2>/dev/null)
new="$SBDNS_MARK"$'\n'"nameserver 2a00:1098:2b::1"$'\n'"nameserver 2a00:1098:2c::1"
for x in $old; do [[ " $SBDNS_NAT64 " == *" $x "* ]] || { new+=$'\n'"nameserver $x"; break; }; done
rm -f $SBRESOLV && printf '%s\n' "$new" > $SBRESOLV
if curl -s6m8 -o /dev/null https://github.com 2>/dev/null; then
yellow "检测到 纯IPV6 VPS，已添加NAT64 DNS（原配置备份于 $SBDNS_BAK，卸载时恢复）"
else
sbdns_restore >/dev/null
red "纯IPV6 VPS：NAT64 DNS 不可用，已恢复原DNS配置；如无法访问Github，请向VPS商家咨询DNS64/NAT64"
fi
}
# 删除 nat PREROUTING 中 DNAT 到指定 udp 端口的规则（端口跳跃），IPv4 与 IPv6
sbunhop(){
local p t r
for p in $1; do
for t in iptables ip6tables; do
command -v $t >/dev/null 2>&1 || continue
$t -t nat -S PREROUTING 2>/dev/null | grep -E -- "-p udp .*-j DNAT --to-destination :$p\$" | sed 's/^-A /-D /' | while read -r r; do
$t -t nat $r >/dev/null 2>&1
done
done
done
}
v6(){
v4orv6(){
if sbnet4; then
ipv=prefer_ipv4
sbdns_restore
elif sbnet6; then
echo
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
ipv=prefer_ipv6
sbdns_nat64
else
# IPv4、IPv6 都检测不到（网络暂时故障）：不修改系统DNS
ipv=prefer_ipv4
yellow "未能检测到可用的 IPv4/IPv6 网络，未修改系统DNS"
fi
if sbnet6; then
endip="2606:4700:d0::a29f:c001"
else
endip="162.159.192.1"
fi
}
warpcheck
if [[ ! $wgcfv4 =~ on|plus && ! $wgcfv6 =~ on|plus ]]; then
v4orv6
else
systemctl stop wg-quick@wgcf >/dev/null 2>&1
kill -15 $(pgrep warp-go) >/dev/null 2>&1 && sleep 2
v4orv6
systemctl start wg-quick@wgcf >/dev/null 2>&1
systemctl restart warp-go >/dev/null 2>&1
systemctl enable warp-go >/dev/null 2>&1
systemctl start warp-go >/dev/null 2>&1
fi
}

close(){
systemctl stop firewalld.service >/dev/null 2>&1
systemctl disable firewalld.service >/dev/null 2>&1
setenforce 0 >/dev/null 2>&1
ufw disable >/dev/null 2>&1
# 开放入站端口：只放开 INPUT/OUTPUT（IPv4 与 IPv6）。
# 原先 `iptables -F`、`-X`、`-t mangle -F` 会清空所有链并删除自定义链（Docker 的 DOCKER/DOCKER-USER 等、
# WARP/WireGuard 的策略路由标记），导致容器网络与其它服务中断；IPv6 防火墙则完全没有处理（纯IPv6 VPS 端口仍不通）
local t
for t in iptables ip6tables; do
command -v $t >/dev/null 2>&1 || continue
$t -P INPUT ACCEPT >/dev/null 2>&1
$t -P OUTPUT ACCEPT >/dev/null 2>&1
$t -F INPUT >/dev/null 2>&1
$t -F OUTPUT >/dev/null 2>&1
# 没有 Docker 时保持原版行为放开转发；有 Docker 时其 FORWARD 规则/策略由 Docker 管理，不改动
if ! $t -S 2>/dev/null | grep -q -- '-N DOCKER'; then
$t -P FORWARD ACCEPT >/dev/null 2>&1
fi
done
netfilter-persistent save >/dev/null 2>&1
service iptables save >/dev/null 2>&1
service ip6tables save >/dev/null 2>&1
# 原先只要安装了 Apache 就停止并禁用（会关掉VPS上正在运行的网站）；现在只在其占用80端口时提示（申请证书需要80端口）
if [[ -n $(apachectl -v 2>/dev/null) ]] && ss -ltnp 2>/dev/null | grep -E ':80 ' | grep -qE 'apache|httpd'; then
yellow "提示：Apache 正在占用80端口，如需用80端口申请域名证书，请先自行停止 Apache"
fi
sleep 1
green "执行开放端口，关闭防火墙完毕"
}

openyn(){
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
readp "是否开放端口，关闭防火墙？\n1、是，关闭本机防火墙、放开所有端口 (回车默认)\n2、否，保留防火墙：稍后设置端口时可选择只放行用到的端口 (更安全)\n请选择【1-2】：" action
if [[ -z $action ]] || [[ "$action" = "1" ]]; then
close
elif [[ "$action" = "2" ]]; then
echo
else
red "输入错误,请重新选择" && openyn
fi
}

# ---------------------------------------------------------------- Sing-box 内核下载
# 原先：curl 不带 -f，GitHub 返回 404 时把错误页面存成 tar.gz；最新版本号靠抓取 GitHub 网页，取不到时下载地址变成 v/sing-box--linux-xxx；
# 升级时下载失败或文件损坏，旧内核仍在原位，于是仍提示「成功升级」。现在下载到临时目录，解压并实际运行 `version` 校验后才替换
# 下载地址与安装目录（测试时可用 SBCORE_URL/SBCORE_DIR 覆盖）：在每个函数内取默认值，不依赖脚本顶层的赋值
sbcorevalid(){
[[ $1 =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(-(alpha|beta|rc)\.([0-9]{1,3}))?$ ]]
}
# 最新正式版（$1=pre 为测试版）：优先用主菜单已查询到的结果，其次 GitHub 跳转地址，最后 jsDelivr
sbcorelatest(){
local v
if [[ $1 == pre ]]; then
v=$precore
if ! sbcorevalid "$v" || [[ $v != *-* ]]; then lapre; v=$precore; fi
if ! sbcorevalid "$v" || [[ $v != *-* ]]; then v=1.15.0-beta.6; fi
v=$(printf '%s\n' "$v" 1.15.0-beta.6 | sort -V | tail -n1)
else
v=$latcore
if ! sbcorevalid "$v" || [[ $v == *-* ]]; then
v=$(curl -fsSLI -o /dev/null -w '%{url_effective}' --max-time 10 https://github.com/SagerNet/sing-box/releases/latest 2>/dev/null | sed -n 's#.*/tag/v##p')
fi
if ! sbcorevalid "$v" || [[ $v == *-* ]]; then lapre; v=$latcore; fi
if ! sbcorevalid "$v" || [[ $v == *-* ]]; then v=1.14.11; fi
v=$(printf '%s\n' "$v" 1.14.11 | sort -V | tail -n1)
fi
printf '%s\n' "$v"
}

# 固定版本的摘要来自 SagerNet 发布资产。其他版本只接受官方不可变发布中的摘要。
sbcorehash(){
local ver=$1 arch=$2 asset="sing-box-$1-linux-$2.tar.gz"
if [[ $ver == 1.14.11 ]]; then
    case $arch in
        amd64) echo 4ee312005becc6cdb9315508f42238d2908eac62cde895d2000aa278ec7feeec; return;;
        arm64) echo ec4d676f4f92b6f75065eb9b8e5ea9a3f4181d0624ba1517b5bebd4409bf4182; return;;
        armv7) echo a5ab2c914082f3f3c20fbb3608ffcc7fc13ca134889a0925dd46e0b64216e137; return;;
    esac
fi
if [[ $ver == 1.15.0-beta.6 ]]; then
    case $arch in
        amd64) echo 740f5378fe1b4c31385755837ebfbd3a87aed2c70dbbd6fd43331202e7d0d340; return;;
        arm64) echo e7d0ac9c8d62d5d60ea915da9a4746845fc98321df15bfa2206d92b1430e296d; return;;
        armv7) echo 7778f9debf1c908af9815055f6415ba6ff107a5f0f0b23c7b5bf33914e5c1225; return;;
    esac
fi
if [[ $ver == 1.14.10 ]]; then
    case $arch in
        amd64) echo 735c69efe07748af75f29ab5cb6c75b233980cc8591cb8439b037e2d1d1d00ef; return;;
        arm64) echo 93eb704158172adbc85b44670a3dc547db43efd4613a99400e84fdc079de7578; return;;
        armv7) echo 5f33cc0f630952d4440ab578e52155c58db344dfaaae1375c91af99ae8f40f4f; return;;
    esac
fi
if [[ $ver == 1.14.9 ]]; then
    case $arch in
        amd64) echo 24cadd90f6907ea0c5786a7dd61a3bfc1aa6b6fd0c4455fcf8737b57f6018f33; return;;
        arm64) echo 4b5430e10694163a03abe0781213a4e1d9120394c21b65edcd6337d1b3a0d505; return;;
        armv7) echo 10c9e594182f92185281fd7c860d50541ccbff7c2b95bfb141e7c006ab8a3cba; return;;
    esac
fi
if [[ $ver == 1.15.0-beta.1 ]]; then
    case $arch in
        amd64) echo de79d0b54d1e633072b97500d914ee22917cbe5cd328b01a1d2a74dc6cc1d686; return;;
        arm64) echo 272396291a0341e97e93fb76e54ed184f4160b3f428f84828410c3fbfd918257; return;;
        armv7) echo db4b84688cc0b4eb8d5f52757acab1cd2c73f8d69683ab85b744afdb5e2f17b7; return;;
    esac
fi
if [[ $ver == 1.15.0-alpha.17 ]]; then
    case $arch in
        amd64) echo dfe082f0966eb185aa96c6a1ad4810a16d58483597c1bc80f181d47a6b019061; return;;
        arm64) echo 974c5535153c4d590ab093189a00a6928459cd48f1c1bebaee774f93885af883; return;;
        armv7) echo f1cec3338088e4fa2275bbc64a5d1aa4e454bbb36ad5db1608bdd9a79a60b6f3; return;;
    esac
fi
curl -q --proto-redir '=https' -fsSL --retry 2 --max-time 20 "https://api.github.com/repos/SagerNet/sing-box/releases/tags/v$ver" |
    jq -er --arg tag "v$ver" --arg name "$asset" '
      select(.immutable == true and .tag_name == $tag) | .assets[]
      | select(.name == $name and .state == "uploaded") | .digest
      | select(type == "string" and test("^sha256:[0-9a-f]{64}$")) | ltrimstr("sha256:")'
}
# 下载并校验内核：sbcorefetch 版本 → 解压后的可执行文件路径（临时目录中）；失败返回非0并说明原因
sbcorefetch(){
local ver=$1 name d digest
: "${SBCORE_DIR:=/etc/s-box}" "${SBCORE_URL:=https://github.com/SagerNet/sing-box/releases/download}"
sbcorevalid "$ver" || { red "内核版本号格式错误：$ver" >&2; return 1; }
digest=$(sbcorehash "$ver" "$cpu") && [[ $digest =~ ^[0-9a-f]{64}$ ]] ||
    { red "无法取得 Sing-box $ver 官方发布的 SHA-256" >&2; return 1; }
name="sing-box-$ver-linux-$cpu"
d=$(mktemp -d "$SBCORE_DIR/.core.XXXXXX" 2>/dev/null) || { red "无法创建临时目录" >&2; return 1; }
if ! curl -q --proto-redir '=https' -fL --retry 2 --connect-timeout 15 ${SBCORE_QUIET:--#} -o "$d/core.tar.gz" "$SBCORE_URL/v$ver/$name.tar.gz"; then
rm -rf "$d"; red "下载 Sing-box $ver 内核失败：版本不存在，或VPS无法访问Github" >&2; return 1
fi
if ! printf '%s  %s\n' "$digest" "$d/core.tar.gz" | sha256sum -c - >/dev/null 2>&1; then
rm -rf "$d"; red "Sing-box $ver 内核压缩包 SHA-256 不符" >&2; return 1
fi
if ! tar xzf "$d/core.tar.gz" -C "$d" "$name/sing-box" 2>/dev/null || [[ ! -s $d/$name/sing-box ]]; then
rm -rf "$d"; red "下载的 Sing-box 内核压缩包不完整或已损坏" >&2; return 1
fi
chmod 755 "$d/$name/sing-box"
if ! "$d/$name/sing-box" version 2>/dev/null | grep -Fxq "sing-box version $ver"; then
rm -rf "$d"; red "下载的 Sing-box 内核无法在本机运行（CPU架构：$cpu）" >&2; return 1
fi
echo "$d/$name/sing-box"
}
# 替换内核：先写到同目录再 mv（原子替换，正在运行的旧内核不受影响）；旧内核保留为 sing-box.bak 供回滚
sbcoreinstall(){
local bin=$1 dir
: "${SBCORE_DIR:=/etc/s-box}" "${SBCORE_URL:=https://github.com/SagerNet/sing-box/releases/download}"
dir=${bin%/*}; dir=${dir%/*}
if [[ -f $SBCORE_DIR/sing-box ]]; then
cp -f "$SBCORE_DIR/sing-box" "$SBCORE_DIR/sing-box.bak" || return 1
fi
cp -f "$bin" "$SBCORE_DIR/sing-box.new" || return 1
chown root:root "$SBCORE_DIR/sing-box.new" 2>/dev/null
chmod 755 "$SBCORE_DIR/sing-box.new" && mv -f "$SBCORE_DIR/sing-box.new" "$SBCORE_DIR/sing-box"
local rc=$?
rm -rf "$dir"
return $rc
}

# 安装第一步：选择内核版本并在后台开始下载（下载期间继续设置证书、端口等），sbcorewait 等待完成
inssb(){
sbcore=$(sbcorelatest)

# 端口设置需要知道内核系列（1.10 没有 Anytls），由版本号即可确定，不必等下载完成
sbnh=$(echo "$sbcore" | cut -d '.' -f 1,2)
: "${SBCORE_DIR:=/etc/s-box}" "${SBCORE_URL:=https://github.com/SagerNet/sing-box/releases/download}"
blue "Sing-box 内核 $sbcore 将在后台下载，请继续完成以下设置"
sbcorelog="$SBCORE_DIR/.core-download.log"
( SBCORE_QUIET=-sS sbcorefetch "$sbcore" > "$sbcorelog.out" 2> "$sbcorelog" ) &
sbcorepid=$!
}
sbcorewait(){
local bin
: "${SBCORE_DIR:=/etc/s-box}" "${SBCORE_URL:=https://github.com/SagerNet/sing-box/releases/download}"
if [[ -n $sbcorepid ]] && kill -0 "$sbcorepid" 2>/dev/null; then
blue "等待 Sing-box 内核下载完成……"
fi
wait "$sbcorepid" 2>/dev/null
bin=$(cat "$sbcorelog.out" 2>/dev/null)
if [[ -z $bin || ! -x $bin ]]; then
# 后台下载失败：前台再试一次并显示进度与原因
sed 's/\x1b\[[0-9;]*m//g' "$sbcorelog" 2>/dev/null | grep -v '^\s*$' | tail -n 3
yellow "重新下载 Sing-box 内核……"
bin=$(sbcorefetch "$sbcore") || { rm -f "$sbcorelog" "$sbcorelog.out"; red "Sing-box 内核安装失败，请检测VPS的网络是否可以访问Github，再运行安装一次"; exit 1; }
fi
rm -f "$sbcorelog" "$sbcorelog.out"
sbcoreinstall "$bin" || { red "Sing-box 内核安装失败"; exit 1; }
rm -f "$SBCORE_DIR/sing-box.bak"
blue "成功安装 Sing-box 内核版本：$("$SBCORE_DIR/sing-box" version | awk '/version/{print $NF}')"
sbnh=$("$SBCORE_DIR/sing-box" version 2>/dev/null | awk '/version/{print $NF}' 2>/dev/null | cut -d '.' -f 1,2)
}

inscertificate(){
ymzs(){
ym_vl_re=apple.com
echo
blue "Vless-reality的SNI域名默认为 apple.com"
tlsyn=true
ym_vm_ws=$(cat /root/ygkkkca/ca.log 2>/dev/null)
certificatec_vmess_ws='/root/ygkkkca/cert.crt'
certificatep_vmess_ws='/root/ygkkkca/private.key'
certificatec_hy2='/root/ygkkkca/cert.crt'
certificatep_hy2='/root/ygkkkca/private.key'
certificatec_tuic='/root/ygkkkca/cert.crt'
certificatep_tuic='/root/ygkkkca/private.key'
certificatec_an='/root/ygkkkca/cert.crt'
certificatep_an='/root/ygkkkca/private.key'
}

zqzs(){
ym_vl_re=apple.com
echo
blue "Vless-reality的SNI域名默认为 apple.com"
tlsyn=false
ym_vm_ws=www.bing.com
certificatec_vmess_ws='/etc/s-box/cert.pem'
certificatep_vmess_ws='/etc/s-box/private.key'
certificatec_hy2='/etc/s-box/cert.pem'
certificatep_hy2='/etc/s-box/private.key'
certificatec_tuic='/etc/s-box/cert.pem'
certificatep_tuic='/etc/s-box/private.key'
certificatec_an='/etc/s-box/cert.pem'
certificatep_an='/etc/s-box/private.key'
}

red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green "二、生成并设置相关证书"
echo
blue "自动生成bing自签证书中……"
openssl ecparam -genkey -name prime256v1 -out /etc/s-box/private.key
openssl req -new -x509 -days 36500 -key /etc/s-box/private.key -out /etc/s-box/cert.pem -subj "/CN=www.bing.com"
echo
if [[ -f /etc/s-box/cert.pem ]]; then
blue "生成bing自签证书成功"
else
red "生成bing自签证书失败" && exit
fi
echo
if [[ -f /root/ygkkkca/cert.crt && -f /root/ygkkkca/private.key && -s /root/ygkkkca/cert.crt && -s /root/ygkkkca/private.key ]]; then
yellow "经检测，之前已使用Acme-yg脚本申请过Acme域名IP证书：$(cat /root/ygkkkca/ca.log) "
green "是否使用 $(cat /root/ygkkkca/ca.log) 域名IP证书？"
yellow "1：否！使用自签的证书 (回车默认)"
yellow "2：是！使用 $(cat /root/ygkkkca/ca.log) 域名IP证书"
readp "请选择【1-2】：" menu
if [ -z "$menu" ] || [ "$menu" = "1" ] ; then
zqzs
else
ymzs
fi
else
green "是否申请一个Acme域名IP证书？"
yellow "1：否！继续使用自签的证书 (回车默认)"
yellow "2：使用已安装的 ACME 证书"
readp "请选择【1-2】：" menu
if [ -z "$menu" ] || [ "$menu" = "1" ] ; then
zqzs
else
if [[ ! -s /root/ygkkkca/cert.crt || ! -s /root/ygkkkca/private.key ]]; then
red "未找到已安装的 ACME 证书，继续使用自签证书"
zqzs
else
ymzs
fi
fi
fi
}

# 一次输入全部协议端口：顺序 Vless Vmess Hy2 Tuic [Anytls]，空格分隔；0 或留空表示随机
sbportsline(){
local names=("Vless-reality" "Vmess-ws" "Hysteria2" "Tuic5") protos=(TCP TCP UDP UDP) line arr res rnd i v bad ok n ex
[[ "$sbnh" != "1.10" ]] && names+=("Anytls") && protos+=(TCP)
n=${#names[@]}
ex="20001 8080 20003 20004"; [[ $n -eq 5 ]] && ex+=" 20005"
while :; do
echo
yellow "请输入 $n 个端口，按以下顺序用空格分隔（某项填 0 表示随机，少填的也随机生成）："
for ((i=0; i<n; i++)); do echo -e "  $((i+1)). ${names[$i]} [${protos[$i]}]"; done
yellow "例：$ex"
yellow "提示：Vmess-ws 要用CDN优选IP时填 8080/8880/2052/2082/2086/2095，开启TLS时填 443/8443/2053/2083/2087/2096"
readp "请输入 $n 个端口：" line || exit 1
read -ra arr <<< "${line//,/ }"
if (( ${#arr[@]} > n )); then
red "需要 $n 个端口，输入了 ${#arr[@]} 个，多于协议数，请重新输入" && continue
fi
res=() rnd=() bad=
for ((i=0; i<n; i++)); do
v=${arr[$i]:-0}
if [[ $v == 0 ]]; then
v=$(shuf -i 10000-65535 -n 1)
while sbportbusy "$v" || [[ " ${res[*]} " == *" $v "* ]]; do v=$(shuf -i 10000-65535 -n 1); done
rnd[$i]=1
elif ! sbportok "$v"; then
bad="第 $((i+1)) 个（${names[$i]}）端口格式错误：$v (需为1-65535的数字)"; break
else
v=$((10#$v))
if sbportbusy "$v"; then bad="第 $((i+1)) 个（${names[$i]}）端口 $v 已被占用或已分配给API"; break; fi
if [[ " ${res[*]} " == *" $v "* ]]; then bad="端口 $v 重复"; break; fi
fi
res+=("$v")
done
[[ -n $bad ]] && red "$bad，请重新输入" && continue
(( ${#arr[@]} < n )) && yellow "只输入了 ${#arr[@]} 个端口，其余 $((n - ${#arr[@]})) 个已随机生成"
for ((i=0; i<n; i++)); do echo -e "  ${names[$i]} [${protos[$i]}]：${res[$i]}$([[ -n ${rnd[$i]} ]] && echo '（随机）')"; done
ok=; readp "回车确认，输入 r 重新输入：" ok
[[ $ok == [rR] ]] && continue
break
done
port_vl_re=${res[0]}
port_vm_ws=${res[1]}
port_hy2=${res[2]}
port_tu=${res[3]}
port_an=${res[4]:-$(shuf -i 10000-65535 -n 1)}
}
sbportok(){
[[ $1 =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}
# 端口已被监听，或已分配给本次安装的其它协议/API（SBRESERVED）
sbportbusy(){
[[ " $SBRESERVED " == *" $1 "* ]] && return 0
ss -tunlp 2>/dev/null | awk '{print $5}' | sed 's/.*://g' | grep -qx "$1"
}
chooseport(){
while :; do
if [[ -z $port ]]; then
port=$(shuf -i 10000-65535 -n 1)
sbportbusy "$port" && port= && continue
break
fi
if ! sbportok "$port"; then
yellow "\n端口格式错误：$port ，请输入1-65535之间的数字"; readp "自定义端口:" port || exit 1; continue
fi
if sbportbusy "$port"; then
yellow "\n端口 $port 已被占用或已分配给其它协议，请重新输入"; readp "自定义端口:" port || exit 1; continue
fi
break
done
port=$((10#$port))
blue "确认的端口：$port"
}

# ---------------------------------------------------------------- 本机防火墙放行端口
# 规格：tcp/443 udp/20003 …；检测当前生效的防火墙（ufw / firewalld / iptables+ip6tables），只添加放行规则，不改动其它规则
sbfwkind(){
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then echo ufw; return; fi
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then echo firewalld; return; fi
local t
for t in iptables ip6tables; do
command -v $t >/dev/null 2>&1 || continue
if $t -S INPUT 2>/dev/null | grep -qE '^-P INPUT (DROP|REJECT)|-j (DROP|REJECT)'; then echo iptables; return; fi
done
echo none
}
sbfwopen(){
local kind spec proto p t
kind=$(sbfwkind)
[[ $kind == none ]] && return 0
for spec in "$@"; do
proto=${spec%%/*} p=${spec##*/}
[[ $proto =~ ^(tcp|udp)$ ]] && sbportok "$p" || continue
case $kind in
ufw) ufw allow "$p/$proto" >/dev/null 2>&1;;
firewalld) firewall-cmd --permanent --add-port="$p/$proto" >/dev/null 2>&1;;
iptables)
for t in iptables ip6tables; do
command -v $t >/dev/null 2>&1 || continue
$t -C INPUT -p "$proto" --dport "$p" -j ACCEPT >/dev/null 2>&1 || $t -I INPUT -p "$proto" --dport "$p" -j ACCEPT >/dev/null 2>&1
done;;
esac
done
case $kind in
firewalld) firewall-cmd --reload >/dev/null 2>&1;;
iptables) netfilter-persistent save >/dev/null 2>&1; service iptables save >/dev/null 2>&1; service ip6tables save >/dev/null 2>&1;;
esac
return 0
}
# 列出端口并询问是否放行；最后提醒云服务商安全组（只能在商家网页后台放行）
sbfwask(){
[[ $# -gt 0 ]] || return 0
local kind tcp udp spec sel desc
for spec in "$@"; do [[ $spec == tcp/* ]] && tcp+="${spec#tcp/} " || udp+="${spec#udp/} "; done
tcp=${tcp% } udp=${udp% }
desc="${tcp:+TCP $tcp}"; [[ -n $udp ]] && desc+="${desc:+  }UDP $udp"
kind=$(sbfwkind)
echo
if [[ $kind == none ]]; then
green "本机防火墙未拦截入站连接，无需放行"
else
yellow "检测到本机防火墙（$kind）正在拦截入站连接，需要放行：$desc"
readp "是否自动放行以上端口？1、放行 (回车默认)  2、不放行，我自己处理：" sel
if [[ $sel != 2 ]]; then
sbfwopen "$@" && green "已在本机防火墙（$kind）放行：$desc"
fi
fi
case $(sbcloud) in
google)
local rules="" x
for x in $tcp; do rules+="tcp:$x,"; done
for x in $udp; do rules+="udp:$x,"; done
red "谷歌云：必须在 VPC 防火墙放行以上端口，否则外部（包括 Worker 面板）无法连接"
yellow "方法1：控制台 → VPC网络 → 防火墙 → 创建防火墙规则：方向「入站」、目标「网络中的所有实例」、来源IPv4范围 0.0.0.0/0、指定的协议和端口填入以上端口"
yellow "方法2：在控制台右上角 Cloud Shell 中执行："
echo "gcloud compute firewall-rules create sing-box-yg-$(date +%m%d%H%M) --direction=INGRESS --action=ALLOW --source-ranges=0.0.0.0/0 --rules=${rules%,}"
;;
*) yellow "如VPS商家网页后台有安全组/防火墙（如甲骨文、AWS、谷歌云、阿里云、腾讯云），还需在后台放行：$desc";;
esac
}

vlport(){
readp "\n${SBSTEP}设置Vless-reality端口 [TCP] (回车跳过为10000-65535之间的随机端口)：" port
chooseport
port_vl_re=$port
}
vmport(){
readp "\n${SBSTEP}设置Vmess-ws端口 [TCP] (回车跳过为随机端口；要用CDN优选IP可填 8080/8880/2052/2082/2086/2095，开TLS时填 443/8443/2053/2083/2087/2096)：" port
chooseport
port_vm_ws=$port
}
hy2port(){
readp "\n${SBSTEP}设置Hysteria2主端口 [UDP] (回车跳过为10000-65535之间的随机端口)：" port
chooseport
port_hy2=$port
}
tu5port(){
readp "\n${SBSTEP}设置Tuic5主端口 [UDP] (回车跳过为10000-65535之间的随机端口)：" port
chooseport
port_tu=$port
}
anport(){
readp "\n${SBSTEP}设置Anytls端口 [TCP] (回车跳过为10000-65535之间的随机端口)：" port
chooseport
port_an=$port
}
# 未被占用、也未分配给其它协议/API的随机端口
sbrandport(){
local v
v=$(shuf -i 10000-65535 -n 1)
while sbportbusy "$v"; do v=$(shuf -i 10000-65535 -n 1); done
echo "$v"
}
# 本次安装要用到的端口（含API端口），供放行防火墙
sbinsports(){
local a=("tcp/$port_vl_re" "tcp/$port_vm_ws" "udp/$port_hy2" "udp/$port_tu")
[[ "$sbnh" != "1.10" ]] && a+=("tcp/$port_an")
[[ -n $sbapi_on && -n $apiport ]] && a+=("tcp/$apiport")
echo "${a[*]}"
}

insport(){
local n=4 i
[[ "$sbnh" != "1.10" ]] && n=5
# API端口已在第零步选定：协议端口不能与之重复
SBRESERVED="${sbapi_on:+$apiport}"
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green "三、设置各个协议端口（共 $n 个：Vless-reality[TCP] Vmess-ws[TCP] Hysteria2[UDP] Tuic5[UDP]$([[ $n -eq 5 ]] && echo ' Anytls[TCP]')）"
yellow "1：全部随机生成 (10000-65535范围内，回车默认)"
yellow "2：一次输入全部 $n 个端口，按上面的顺序用空格分隔 (推荐)"
yellow "3：逐个协议输入"
readp "请输入【1-3】：" port
if [ -z "$port" ] || [ "$port" = "1" ] ; then
if [[ $tlsyn == "true" ]]; then
numbers=("2053" "2083" "2087" "2096" "8443")
else
numbers=("8080" "8880" "2052" "2082" "2086" "2095")
fi
# Vmess-ws 用支持CDN优选IP的标准端口
for i in 1 2 3 4 5 6 7 8 9 10; do
port_vm_ws=${numbers[$RANDOM % ${#numbers[@]}]}
sbportbusy "$port_vm_ws" || break
port_vm_ws=
done
[[ -n $port_vm_ws ]] || port_vm_ws=$(sbrandport)
SBRESERVED+=" $port_vm_ws"
port_vl_re=$(sbrandport); SBRESERVED+=" $port_vl_re"
port_hy2=$(sbrandport); SBRESERVED+=" $port_hy2"
port_tu=$(sbrandport); SBRESERVED+=" $port_tu"
port_an=$(sbrandport); SBRESERVED+=" $port_an"
echo
blue "Vmess-ws 使用支持CDN优选IP的标准端口：$port_vm_ws"
elif [ "$port" = "2" ]; then
sbportsline
else
SBSTEP="(1/$n) "; vlport; SBRESERVED+=" $port_vl_re"
SBSTEP="(2/$n) "; vmport; SBRESERVED+=" $port_vm_ws"
SBSTEP="(3/$n) "; hy2port; SBRESERVED+=" $port_hy2"
SBSTEP="(4/$n) "; tu5port; SBRESERVED+=" $port_tu"
if [[ $n -eq 5 ]]; then
SBSTEP="(5/$n) "; anport; SBRESERVED+=" $port_an"
else
port_an=$(sbrandport)
fi
SBSTEP=
fi
echo
blue "各协议端口确认如下"
blue "Vless-reality：$port_vl_re/TCP"
blue "Vmess-ws     ：$port_vm_ws/TCP"
blue "Hysteria2    ：$port_hy2/UDP"
blue "Tuic5        ：$port_tu/UDP"
if [[ $n -eq 5 ]]; then
blue "Anytls       ：$port_an/TCP"
fi
[[ -n $sbapi_on ]] && blue "API管理      ：$apiport/TCP"
sbfwask $(sbinsports)
SBRESERVED=
}
# 需要内核：在 sbcorewait 之后执行
insuuid(){
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green "四、自动生成各个协议统一的uuid (密码)"
uuid=$(/etc/s-box/sing-box generate uuid)
blue "已确认uuid (密码)：${uuid}"
blue "已确认Vmess的path路径：${uuid}-vm"
}

inssbjsonser(){
cat > /etc/s-box/sb10.json <<EOF
{
"log": {
    "disabled": false,
    "level": "info",
    "timestamp": true, "output": "/etc/s-box/sing-box.log"
  },
  "inbounds": [
    {
      "type": "vless",
      "sniff": true,
      "sniff_override_destination": true,
      "tag": "vless-sb",
      "listen": "::",
      "listen_port": ${port_vl_re},
      "users": [
        {
          "uuid": "${uuid}",
          "flow": "xtls-rprx-vision"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "${ym_vl_re}",
          "reality": {
          "enabled": true,
          "handshake": {
            "server": "${ym_vl_re}",
            "server_port": 443
          },
          "private_key": "$private_key",
          "short_id": ["$short_id"]
        }
      }
    },
{
        "type": "vmess",
        "sniff": true,
        "sniff_override_destination": true,
        "tag": "vmess-sb",
        "listen": "::",
        "listen_port": ${port_vm_ws},
        "users": [
            {
                "uuid": "${uuid}",
                "alterId": 0
            }
        ],
        "transport": {
            "type": "ws",
            "path": "${uuid}-vm",
            "max_early_data":2048,
            "early_data_header_name": "Sec-WebSocket-Protocol"    
        },
        "tls":{
                "enabled": ${tlsyn},
                "server_name": "${ym_vm_ws}",
                "certificate_path": "$certificatec_vmess_ws",
                "key_path": "$certificatep_vmess_ws"
            }
    }, 
    {
        "type": "hysteria2",
        "sniff": true,
        "sniff_override_destination": true,
        "tag": "hy2-sb",
        "listen": "::",
        "listen_port": ${port_hy2},
        "users": [
            {
                "password": "${uuid}"
            }
        ],
        "ignore_client_bandwidth":false,
        "tls": {
            "enabled": true,
            "alpn": [
                "h3"
            ],
            "certificate_path": "$certificatec_hy2",
            "key_path": "$certificatep_hy2"
        }
    },
        {
            "type":"tuic",
            "sniff": true,
            "sniff_override_destination": true,
            "tag": "tuic5-sb",
            "listen": "::",
            "listen_port": ${port_tu},
            "users": [
                {
                    "uuid": "${uuid}",
                    "password": "${uuid}"
                }
            ],
            "congestion_control": "bbr",
            "tls":{
                "enabled": true,
                "alpn": [
                    "h3"
                ],
                "certificate_path": "$certificatec_tuic",
                "key_path": "$certificatep_tuic"
            }
        }
],
"outbounds": [
{
"type":"direct",
"tag":"direct",
"domain_strategy": "$ipv"
},
{
"type":"direct",
"tag": "vps-outbound-v4", 
"domain_strategy":"prefer_ipv4"
},
{
"type":"direct",
"tag": "vps-outbound-v6",
"domain_strategy":"prefer_ipv6"
},
{
"type": "socks",
"tag": "socks-out",
"server": "127.0.0.1",
"server_port": 40000,
"version": "5"
},
{
"type":"direct",
"tag":"socks-IPv4-out",
"detour":"socks-out",
"domain_strategy":"prefer_ipv4"
},
{
"type":"direct",
"tag":"socks-IPv6-out",
"detour":"socks-out",
"domain_strategy":"prefer_ipv6"
},
{
"type":"direct",
"tag":"warp-IPv4-out",
"detour":"wireguard-out",
"domain_strategy":"prefer_ipv4"
},
{
"type":"direct",
"tag":"warp-IPv6-out",
"detour":"wireguard-out",
"domain_strategy":"prefer_ipv6"
},
{
"type":"wireguard",
"tag":"wireguard-out",
"server":"$endip",
"server_port":2408,
"local_address":[
"172.16.0.2/32",
"${v6}/128"
],
"private_key":"$pvk",
"peer_public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
"reserved":$res
},
{
"type": "block",
"tag": "block"
}
],
"route":{
"rules":[
{
"protocol": [
"quic",
"stun"
],
"outbound": "block"
},
{
"outbound":"warp-IPv4-out",
"domain_suffix": [
"yg_kkk"
]
,"geosite": [
"yg_kkk"
]
},
{
"outbound":"warp-IPv6-out",
"domain_suffix": [
"yg_kkk"
]
,"geosite": [
"yg_kkk"
]
},
{
"outbound":"socks-IPv4-out",
"domain_suffix": [
"yg_kkk"
]
,"geosite": [
"yg_kkk"
]
},
{
"outbound":"socks-IPv6-out",
"domain_suffix": [
"yg_kkk"
]
,"geosite": [
"yg_kkk"
]
},
{
"outbound":"vps-outbound-v4",
"domain_suffix": [
"yg_kkk"
]
,"geosite": [
"yg_kkk"
]
},
{
"outbound":"vps-outbound-v6",
"domain_suffix": [
"yg_kkk"
]
,"geosite": [
"yg_kkk"
]
},
{
"outbound": "direct",
"network": "udp,tcp"
}
]
}
}
EOF

cat > /etc/s-box/sb11.json <<EOF
{
"log": {
    "disabled": false,
    "level": "info",
    "timestamp": true, "output": "/etc/s-box/sing-box.log"
  },
  "inbounds": [
    {
      "type": "vless",

      
      "tag": "vless-sb",
      "listen": "::",
      "listen_port": ${port_vl_re},
      "users": [
        {
          "uuid": "${uuid}",
          "flow": "xtls-rprx-vision"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "${ym_vl_re}",
          "reality": {
          "enabled": true,
          "handshake": {
            "server": "${ym_vl_re}",
            "server_port": 443
          },
          "private_key": "$private_key",
          "short_id": ["$short_id"]
        }
      }
    },
{
        "type": "vmess",

 
        "tag": "vmess-sb",
        "listen": "::",
        "listen_port": ${port_vm_ws},
        "users": [
            {
                "uuid": "${uuid}",
                "alterId": 0
            }
        ],
        "transport": {
            "type": "ws",
            "path": "${uuid}-vm",
            "max_early_data":2048,
            "early_data_header_name": "Sec-WebSocket-Protocol"    
        },
        "tls":{
                "enabled": ${tlsyn},
                "server_name": "${ym_vm_ws}",
                "certificate_path": "$certificatec_vmess_ws",
                "key_path": "$certificatep_vmess_ws"
            }
    }, 
    {
        "type": "hysteria2",

 
        "tag": "hy2-sb",
        "listen": "::",
        "listen_port": ${port_hy2},
        "users": [
            {
                "password": "${uuid}"
            }
        ],
        "ignore_client_bandwidth":false,
        "tls": {
            "enabled": true,
            "alpn": [
                "h3"
            ],
            "certificate_path": "$certificatec_hy2",
            "key_path": "$certificatep_hy2"
        }
    },
        {
            "type":"tuic",

     
            "tag": "tuic5-sb",
            "listen": "::",
            "listen_port": ${port_tu},
            "users": [
                {
                    "uuid": "${uuid}",
                    "password": "${uuid}"
                }
            ],
            "congestion_control": "bbr",
            "tls":{
                "enabled": true,
                "alpn": [
                    "h3"
                ],
                "certificate_path": "$certificatec_tuic",
                "key_path": "$certificatep_tuic"
            }
        },
        {
            "type":"anytls",
            "tag":"anytls-sb",
            "listen":"::",
            "listen_port":${port_an},
            "users":[
                {
                  "password":"${uuid}"
                }
            ],
            "padding_scheme":[],
            "tls":{
                "enabled": true,
                "certificate_path": "$certificatec_an",
                "key_path": "$certificatep_an"
            }
        }
],
"endpoints":[
{
"type":"wireguard",
"tag":"warp-out",
"address":[
"172.16.0.2/32",
"${v6}/128"
],
"private_key":"$pvk",
"peers": [
{
"address": "$endip",
"port":2408,
"public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
"allowed_ips": [
"0.0.0.0/0",
"::/0"
],
"reserved":$res
}
]
}
],









"outbounds": [
{
"type":"direct",
"tag":"direct"
},
{
"type": "socks",
"tag": "socks-out",
"server": "127.0.0.1",
"server_port": 40000,
"version": "5"
}
],
"route":{
"rules":[
{
 "action": "sniff"
},
{
"action": "resolve",
"domain_suffix":[
"yg_kkk"
],
"strategy": "prefer_ipv4"
},
{
"action": "resolve",
"domain_suffix":[
"yg_kkk"
],
"strategy": "prefer_ipv6"
},
{
"domain_suffix":[
"yg_kkk"
],
"outbound":"socks-out"
},
{
"domain_suffix":[
"yg_kkk"
],
"outbound":"warp-out"
},
{
"outbound": "direct",
"network": "udp,tcp"
}
]
}
}
EOF
[[ "$sbnh" == "1.10" ]] && num=10 || num=11
cp /etc/s-box/sb${num}.json /etc/s-box/sb.json
}

sbservice(){
if command -v apk >/dev/null 2>&1; then
echo '#!/sbin/openrc-run
description="sing-box service"
command="/etc/s-box/sing-box"
command_args="run -c /etc/s-box/sb.json"
command_background=true
pidfile="/var/run/sing-box.pid"' > /etc/init.d/sing-box
chmod +x /etc/init.d/sing-box
rc-update add sing-box default
rc-service sing-box start
else
cat > /etc/systemd/system/sing-box.service <<EOF
[Unit]
After=network.target nss-lookup.target
[Service]
User=root
WorkingDirectory=/root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
ExecStart=/etc/s-box/sing-box run -c /etc/s-box/sb.json
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=10
LimitNOFILE=infinity
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable sing-box >/dev/null 2>&1
systemctl restart sing-box
fi
}

sbdiag(){
yellow "配置检查 (sing-box check)："
/etc/s-box/sing-box check -c /etc/s-box/sb.json 2>&1 | tail -n 5
yellow "最近运行日志："
if [[ -s /etc/s-box/sing-box.log ]]; then
tail -n 10 /etc/s-box/sing-box.log
elif command -v journalctl >/dev/null 2>&1; then
journalctl -u sing-box -n 10 --no-pager -o cat 2>/dev/null
fi
yellow "可将以上信息反馈，或尝试主菜单8切换内核版本"
}

ipuuid(){
if command -v apk >/dev/null 2>&1; then
status_cmd="rc-service sing-box status"
status_pattern="started"
else
status_cmd="systemctl is-active sing-box"
status_pattern="active"
fi
# 刚启动/重启时服务可能尚未就绪，最多等待5秒
for i in 1 2 3 4 5; do
[[ -n $($status_cmd 2>/dev/null | grep -w "$status_pattern") ]] && break
sleep 1
done
if [[ -n $($status_cmd 2>/dev/null | grep -w "$status_pattern") && -f '/etc/s-box/sb.json' ]]; then
# 安装时已在开头后台查询本机IP（v4v6_start），这里直接取结果；其它情况现在查询
v4v6_collect
if [[ -n $v4 && -n $v6 ]]; then
green "调整IPv4/IPV6配置输出"
yellow "1：刷新本地IP，使用IPV4配置输出 (回车默认) "
yellow "2：刷新本地IP，使用IPV6配置输出"
readp "请选择【1-2】：" menu
if [ -z "$menu" ] || [ "$menu" = "1" ]; then
server_ip="$v4"
echo "$server_ip" > /etc/s-box/server_ip.log
server_ipcl="$v4"
echo "$server_ipcl" > /etc/s-box/server_ipcl.log
else
server_ip="[$v6]"
echo "$server_ip" > /etc/s-box/server_ip.log
server_ipcl="$v6"
echo "$server_ipcl" > /etc/s-box/server_ipcl.log
fi
else
yellow "VPS并不是双栈VPS，不支持IP配置输出的切换"
serip=${v4:-$v6}
# 所有方式都取不到公网IP：节点链接与API对接信息都需要它，请用户手动填写，不留空
while [[ -z $serip ]]; do
red "未能自动获取本机公网IP（谷歌云等平台可在控制台「外部IP」一栏查看）"
readp "请输入本机公网IPv4或IPv6地址：" serip || break
serip=${serip#[}; serip=${serip%]}
sbisip4 "$serip" || sbisip6 "$serip" || { red "IP格式不正确或为内网地址：$serip"; serip=; }
done
if [[ "$serip" =~ : ]]; then
server_ip="[$serip]"
echo "$server_ip" > /etc/s-box/server_ip.log
server_ipcl="$serip"
echo "$server_ipcl" > /etc/s-box/server_ipcl.log
else
server_ip="$serip"
echo "$server_ip" > /etc/s-box/server_ip.log
server_ipcl="$serip"
echo "$server_ipcl" > /etc/s-box/server_ipcl.log
fi
fi
else
red "Sing-box服务未运行"
sbdiag
exit
fi
}

wgcfgo(){
warpcheck
if [[ ! $wgcfv4 =~ on|plus && ! $wgcfv6 =~ on|plus ]]; then
ipuuid
else
systemctl stop wg-quick@wgcf >/dev/null 2>&1
kill -15 $(pgrep warp-go) >/dev/null 2>&1 && sleep 2
ipuuid
systemctl start wg-quick@wgcf >/dev/null 2>&1
systemctl restart warp-go >/dev/null 2>&1
systemctl enable warp-go >/dev/null 2>&1
systemctl start warp-go >/dev/null 2>&1
fi
}

sb_share_json(){
if [[ $# -eq 0 && -n ${sb_share_config:-} ]]; then
    printf '%s\n' "$sb_share_config"
    return
fi
jq -Rse '
    def quoted: "(?<quoted>\"(?:\\\\.|[^\"\\\\])*\")";
    gsub(quoted + "|//[^\\r\\n]*|/\\*[\\s\\S]*?\\*/"; .quoted // "")
    | gsub(quoted + "|,(?=\\s*[}\\]])"; .quoted // "")
    | fromjson
    | select(type == "object")
' "${1:-/etc/s-box/sb.json}"
}

result_vl_vm_hy_tu(){
# sb.json 中用到的字段一次读取（原先每个字段单独运行一次 sed + jq，共15次）；顺序见下方 jq 表达式
local sbj
readarray -t sbj < <(sb_share_json | jq -r '[.inbounds[0].users[0].uuid, .inbounds[0].listen_port, .inbounds[0].tls.server_name, .inbounds[0].tls.reality.short_id[0], .inbounds[1].transport.path, .inbounds[1].listen_port, .inbounds[1].tls.enabled, .inbounds[1].tls.server_name, .inbounds[2].listen_port, .inbounds[2].tls.key_path, .inbounds[3].listen_port, .inbounds[3].tls.key_path, .inbounds[4].listen_port, .inbounds[4].tls.key_path] | .[] | tostring' 2>/dev/null)
if [[ -f /root/ygkkkca/cert.crt && -f /root/ygkkkca/private.key && -s /root/ygkkkca/cert.crt && -s /root/ygkkkca/private.key ]]; then
ym=`bash ~/.acme.sh/acme.sh --list | tail -1 | awk '{print $1}'`
echo $ym > /root/ygkkkca/ca.log
fi
rm -rf /etc/s-box/vm_ws_argo.txt /etc/s-box/vm_ws.txt /etc/s-box/vm_ws_tls.txt
server_ip=$(cat /etc/s-box/server_ip.log)
server_ipcl=$(cat /etc/s-box/server_ipcl.log)
uuid=${sbj[0]}
vl_port=${sbj[1]}
vl_name=${sbj[2]}
public_key=$(cat /etc/s-box/public.key)
short_id=${sbj[3]}
argo=$(cat /etc/s-box/argo.log 2>/dev/null | grep -a trycloudflare.com | awk 'NR==2{print}' | awk -F// '{print $2}' | awk '{print $1}')
ws_path=${sbj[4]}
vm_port=${sbj[5]}
tls=${sbj[6]}
vm_name=${sbj[7]}
if [[ "$tls" = "false" ]]; then
if [[ -f /etc/s-box/cfymjx.txt ]]; then
vm_name=$(cat /etc/s-box/cfymjx.txt 2>/dev/null)
else
vm_name=${sbj[7]}
fi
vmadd_local=$server_ipcl
vmadd_are_local=$server_ip
else
vmadd_local=$vm_name
vmadd_are_local=$vm_name
fi
if [[ -f /etc/s-box/cfvmadd_local.txt ]]; then
vmadd_local=$(cat /etc/s-box/cfvmadd_local.txt 2>/dev/null)
vmadd_are_local=$(cat /etc/s-box/cfvmadd_local.txt 2>/dev/null)
else
if [[ "$tls" = "false" ]]; then
if [[ -f /etc/s-box/cfymjx.txt ]]; then
vm_name=$(cat /etc/s-box/cfymjx.txt 2>/dev/null)
else
vm_name=${sbj[7]}
fi
vmadd_local=$server_ipcl
vmadd_are_local=$server_ip
else
vmadd_local=$vm_name
vmadd_are_local=$vm_name
fi
fi
if [[ -f /etc/s-box/cfvmadd_argo.txt ]]; then
vmadd_argo=$(cat /etc/s-box/cfvmadd_argo.txt 2>/dev/null)
else
vmadd_argo=cloudflare-ech.com
fi
hy2_port=${sbj[8]}
hy2_ports=$(iptables -t nat -nL --line 2>/dev/null | grep -w "$hy2_port" | awk '{print $8}' | sed 's/dpts://; s/dpt://' | tr '\n' ',' | sed 's/,$//')
if [[ -n $hy2_ports ]]; then
cmhy2pt=$(echo $hy2_ports | tr ':' '-')
hyps="&mport=$cmhy2pt"
sbhy2pt=$(echo "$hy2_ports" | grep -o '[0-9]\+:[0-9]\+' | sed 's/.*/"&"/' | paste -sd,)
else
hyps=
fi
ym=$(cat /root/ygkkkca/ca.log 2>/dev/null)
hy2_sniname=${sbj[9]}
if [[ "$hy2_sniname" = '/etc/s-box/private.key' ]]; then
SHA256=$(openssl x509 -in /etc/s-box/cert.pem -outform DER | sha256sum | awk '{print $1}')
echo "$SHA256" > /etc/s-box/SHA256.txt
SHA256=$(cat /etc/s-box/SHA256.txt)
hy2_name=www.bing.com
sb_hy2_ip=$server_ip
cl_hy2_ip=$server_ipcl
ins_hy2=1
hy2_ins=true
else
hy2_name=$ym
sb_hy2_ip=$ym
cl_hy2_ip=$ym
ins_hy2=0
hy2_ins=false
SHA256=
fi
tu5_port=${sbj[10]}
ym=$(cat /root/ygkkkca/ca.log 2>/dev/null)
tu5_sniname=${sbj[11]}
if [[ "$tu5_sniname" = '/etc/s-box/private.key' ]]; then
tu5_name=www.bing.com
sb_tu5_ip=$server_ip
cl_tu5_ip=$server_ipcl
ins=1
tu5_ins=true
else
tu5_name=$ym
sb_tu5_ip=$ym
cl_tu5_ip=$ym
ins=0
tu5_ins=false
fi
an_port=${sbj[12]}
ym=$(cat /root/ygkkkca/ca.log 2>/dev/null)
an_sniname=${sbj[13]}
if [[ "$an_sniname" = '/etc/s-box/private.key' ]]; then
an_name=www.bing.com
sb_an_ip=$server_ip
cl_an_ip=$server_ipcl
ins_an=1
an_ins=true
else
an_name=$ym
sb_an_ip=$ym
cl_an_ip=$ym
ins_an=0
an_ins=false
fi
}

resvless(){
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
vl_link="vless://$uuid@$server_ip:$vl_port?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$vl_name&fp=chrome&pbk=$public_key&sid=$short_id&type=tcp&headerType=none#vl-reality-$hostname"
echo "$vl_link" > /etc/s-box/vl_reality.txt
red "🚀【 vless-reality-vision 】节点信息如下：" && sbsleep 2
echo
echo "分享链接【v2ran(切换singbox内核)、nekobox、小火箭shadowrocket】"
echo -e "${yellow}$vl_link${plain}"
echo
echo "二维码【v2ran(切换singbox内核)、nekobox、小火箭shadowrocket】"
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/vl_reality.txt)"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
}

resvmess(){
if [[ "$tls" = "false" ]]; then
if ps -ef 2>/dev/null | grep "[l]ocalhost:$(sb_share_json | jq -r '.inbounds[1].listen_port')" >/dev/null 2>&1; then
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "🚀【 vmess-ws(tls)+Argo 】临时节点信息如下(可选择3-8-3，自定义CDN优选地址)：" && sbsleep 2
echo
echo "分享链接【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo -e "${yellow}vmess://$(echo '{"add":"'$vmadd_argo'","aid":"0","host":"'$argo'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"443","ps":"'vm-argo-$hostname'","tls":"tls","sni":"'$argo'","fp":"chrome","type":"none","v":"2"}' | base64 -w 0)${plain}"
echo
echo "二维码【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo 'vmess://'$(echo '{"add":"'$vmadd_argo'","aid":"0","host":"'$argo'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"443","ps":"'vm-argo-$hostname'","tls":"tls","sni":"'$argo'","fp":"chrome","type":"none","v":"2"}' | base64 -w 0) > /etc/s-box/vm_ws_argols.txt
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/vm_ws_argols.txt)"
fi
if ps -ef 2>/dev/null | grep -q '[c]loudflared.*run'; then
argogd=$(cat /etc/s-box/sbargoym.log 2>/dev/null)
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "🚀【 vmess-ws(tls)+Argo 】固定节点信息如下 (可选择3-8-3，自定义CDN优选地址)：" && sbsleep 2
echo
echo "分享链接【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo -e "${yellow}vmess://$(echo '{"add":"'$vmadd_argo'","aid":"0","host":"'$argogd'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"443","ps":"'vm-argo-$hostname'","tls":"tls","sni":"'$argogd'","fp":"chrome","type":"none","v":"2"}' | base64 -w 0)${plain}"
echo
echo "二维码【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo 'vmess://'$(echo '{"add":"'$vmadd_argo'","aid":"0","host":"'$argogd'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"443","ps":"'vm-argo-$hostname'","tls":"tls","sni":"'$argogd'","fp":"chrome","type":"none","v":"2"}' | base64 -w 0) > /etc/s-box/vm_ws_argogd.txt
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/vm_ws_argogd.txt)"
fi
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "🚀【 vmess-ws 】节点信息如下 (建议选择3-8-1，设置为CDN优选节点)：" && sbsleep 2
echo
echo "分享链接【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo -e "${yellow}vmess://$(echo '{"add":"'$vmadd_are_local'","aid":"0","host":"'$vm_name'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"'$vm_port'","ps":"'vm-ws-$hostname'","tls":"","type":"none","v":"2"}' | base64 -w 0)${plain}"
echo
echo "二维码【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo 'vmess://'$(echo '{"add":"'$vmadd_are_local'","aid":"0","host":"'$vm_name'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"'$vm_port'","ps":"'vm-ws-$hostname'","tls":"","type":"none","v":"2"}' | base64 -w 0) > /etc/s-box/vm_ws.txt
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/vm_ws.txt)"
else
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "🚀【 vmess-ws-tls 】节点信息如下 (建议选择3-8-1，设置为CDN优选节点)：" && sbsleep 2
echo
echo "分享链接【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo -e "${yellow}vmess://$(echo '{"add":"'$vmadd_are_local'","aid":"0","host":"'$vm_name'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"'$vm_port'","ps":"'vm-ws-tls-$hostname'","tls":"tls","sni":"'$vm_name'","fp":"chrome","type":"none","v":"2"}' | base64 -w 0)${plain}"
echo
echo "二维码【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo 'vmess://'$(echo '{"add":"'$vmadd_are_local'","aid":"0","host":"'$vm_name'","id":"'$uuid'","net":"ws","path":"'$ws_path'","port":"'$vm_port'","ps":"'vm-ws-tls-$hostname'","tls":"tls","sni":"'$vm_name'","fp":"chrome","type":"none","v":"2"}' | base64 -w 0) > /etc/s-box/vm_ws_tls.txt
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/vm_ws_tls.txt)"
fi
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
}

reshy2(){
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
hy2_link="hysteria2://$uuid@$sb_hy2_ip:$hy2_port?security=tls&alpn=h3&insecure=0&allowInsecure=0$hyps&sni=$hy2_name${SHA256:+&pinSHA256=$SHA256}#hy2-$hostname"
#hy2_link="hysteria2://$uuid@$sb_hy2_ip:$hy2_port?security=tls&alpn=h3&insecure=$ins_hy2&allowInsecure=$ins_hy2$hyps&sni=$hy2_name#hy2-$hostname"
echo "$hy2_link" > /etc/s-box/hy2.txt
red "🚀【 Hysteria-2 】节点信息如下：" && sbsleep 2
echo
echo "分享链接【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
echo -e "${yellow}$hy2_link${plain}"
echo
echo "二维码【v2rayn、v2rayng、nekobox、小火箭shadowrocket】"
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/hy2.txt)"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
}

restu5(){
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
tuic5_link="tuic://$uuid:$uuid@$sb_tu5_ip:$tu5_port?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=$tu5_name&insecure=$ins&allowInsecure=$ins&allow_insecure=$ins#tu5-$hostname"
echo "$tuic5_link" > /etc/s-box/tuic5.txt
red "🚀【 Tuic-v5 】节点信息如下：" && sbsleep 2
echo
echo "分享链接【v2rayn、nekobox、小火箭shadowrocket】"
echo -e "${yellow}$tuic5_link${plain}"
echo
echo "二维码【v2rayn、nekobox、小火箭shadowrocket】"
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/tuic5.txt)"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
}

resan(){
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
an_link="anytls://$uuid@$sb_an_ip:$an_port?sni=$an_name&allowInsecure=$ins_an&insecure=$ins_an#anytls-$hostname"
echo "$an_link" > /etc/s-box/an.txt
red "🚀【 Anytls】节点信息如下：" && sbsleep 2
echo
echo "分享链接【v2rayn、小火箭shadowrocket】"
echo -e "${yellow}$an_link${plain}"
echo
echo "二维码【v2rayn、nekobox、小火箭shadowrocket】"
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/an.txt)"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
}

sb_client(){

sbhy2ports(){
if [[ -n $hy2_ports ]]; then
    cat <<EOF
  "server_ports": [ $sbhy2pt ],
EOF
fi
}

sbany1(){
  if [[ "$sbnh" != "1.10" ]]; then
    echo "\"anytls-$hostname\","
  fi
}
clany1(){
  if [[ "$sbnh" != "1.10" ]]; then
    echo "- anytls-$hostname"
  fi
}
sbany2(){
  if [[ "$sbnh" != "1.10" ]]; then
    cat <<EOF
         {
            "type": "anytls",
            "tag": "anytls-$hostname",
            "server": "$sb_an_ip",
            "server_port": $an_port,
            "password": "$uuid",
            "idle_session_check_interval": "30s",
            "idle_session_timeout": "30s",
            "min_idle_session": 5,
            "tls": {
                "enabled": true,
                "insecure": $an_ins,
                "server_name": "$an_name"
            }
         },
EOF
  fi
}
clany2(){
  if [[ "$sbnh" != "1.10" ]]; then
    cat <<EOF
- name: anytls-$hostname
  type: anytls
  server: $cl_an_ip
  port: $an_port
  password: $uuid
  client-fingerprint: chrome
  udp: true
  idle-session-check-interval: 30
  idle-session-timeout: 30
  sni: $an_name
  skip-cert-verify: $an_ins
EOF
  fi
}

sball(){
cat <<EOF
{
  "log": {
    "level": "info",
    "timestamp": true
  },
  "http_clients": [
    {
      "tag": "rule-set-direct"
    }
  ],
  "dns": {
    "servers": [
      {
        "type": "fakeip",
        "tag": "fakeip",
        "inet4_range": "198.18.0.0/15",
        "inet6_range": "fc00::/18"
      },
      {
        "type": "udp",
        "tag": "dns-cn",
        "server": "223.5.5.5",
        "server_port": 53
      },
      {
        "type": "https",
        "tag": "dns-proxy",
        "server": "dns.google",
        "domain_resolver": "dns-cn",
        "detour": "proxy"
      }
    ],
    "rules": [
      {
        "rule_set": [
          "geosite-cn"
        ],
        "action": "route",
        "server": "dns-cn"
      },
      {
        "query_type": [
          "A",
          "AAAA"
        ],
        "action": "route",
        "server": "fakeip"
      }
    ],
    "final": "dns-proxy",
    "strategy": "prefer_ipv4",
    "cache_capacity": 8192,
    "optimistic": {
      "enabled": true,
      "timeout": "1h"
    },
    "timeout": "10s",
    "reverse_mapping": true
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "address": [
        "172.19.0.1/30",
        "fdfe:dcba:9876::1/126"
      ],
      "auto_route": true,
      "strict_route": true,
      "mtu": 1420
    }
  ],
  "route": {
    "default_http_client": "rule-set-direct",
    "default_domain_resolver": "dns-cn",
    "auto_detect_interface": true,
    "rule_set": [
      {
        "tag": "geosite-cn",
        "type": "remote",
        "format": "binary",
        "url": "https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geosite/cn.srs"
      },
      {
        "tag": "geoip-cn",
        "type": "remote",
        "format": "binary",
        "url": "https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip/cn.srs"
      }
    ],
    "rules": [
      {
        "inbound": [
          "tun-in"
        ],
        "protocol": [
          "dns"
        ],
        "action": "hijack-dns"
      },
      {
        "clash_mode": "Global",
        "action": "route",
        "outbound": "proxy"
      },
      {
        "ip_is_private": true,
        "action": "route",
        "outbound": "direct"
      },
      {
        "rule_set": [
          "geosite-cn"
        ],
        "action": "route",
        "outbound": "direct"
      },
      {
        "rule_set": [
          "geoip-cn"
        ],
        "action": "route",
        "outbound": "direct"
      },
      {
        "clash_mode": "Direct",
        "action": "route",
        "outbound": "direct"
      },
      {
        "network": [
          "tcp",
          "udp"
        ],
        "port": 853,
        "action": "reject"
      }
    ],
    "final": "proxy"
  },
  "experimental": {
    "cache_file": {
      "enabled": true,
      "store_dns": true
    },
    "clash_api": {
      "external_controller": "127.0.0.1:9090",
      "external_ui": "ui",
      "default_mode": "Rule"
    }
  },
  "outbounds": [
    {
      "type": "vless",
      "tag": "vless-$hostname",
      "server": "$server_ipcl",
      "server_port": $vl_port,
      "uuid": "$uuid",
      "flow": "xtls-rprx-vision",
      "tls": {
        "enabled": true,
        "server_name": "$vl_name",
        "utls": {
          "enabled": true,
          "fingerprint": "chrome"
        },
      "reality": {
          "enabled": true,
          "public_key": "$public_key",
          "short_id": "$short_id"
        }
      }
    },
{
            "server": "$vmadd_local",
            "server_port": $vm_port,
            "tag": "vmess-$hostname",
            "tls": {
                "enabled": $tls,
                "server_name": "$vm_name",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$vm_name"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },

    {
        "type": "hysteria2",
        "tag": "hy2-$hostname",
        "server": "$cl_hy2_ip",
        "server_port": $hy2_port,
$(sbhy2ports)
        "password": "$uuid",
        "tls": {
            "enabled": true,
            "server_name": "$hy2_name",
            "insecure": $hy2_ins,
            "alpn": [
                "h3"
            ]
        }
    },
        {
            "type":"tuic",
            "tag": "tuic5-$hostname",
            "server": "$cl_tu5_ip",
            "server_port": $tu5_port,
            "uuid": "$uuid",
            "password": "$uuid",
            "congestion_control": "bbr",
            "udp_relay_mode": "native",
            "udp_over_stream": false,
            "zero_rtt_handshake": false,
            "heartbeat": "10s",
            "tls":{
                "enabled": true,
                "server_name": "$tu5_name",
                "insecure": $tu5_ins,
                "alpn": [
                    "h3"
                ]
            }
        },
EOF
}

clall(){
cat <<EOF
port: 7890
allow-lan: true
mode: rule
log-level: info
unified-delay: true
dns:
  enable: true 
  listen: "0.0.0.0:1053"
  ipv6: true
  prefer-h3: false
  respect-rules: true
  use-system-hosts: false
  cache-algorithm: "arc"
  enhanced-mode: "fake-ip"
  fake-ip-range: "198.18.0.1/16"
  fake-ip-filter:
    - "+.lan"
    - "+.local"
    - "+.msftconnecttest.com"
    - "+.msftncsi.com"
    - "localhost.ptlogin2.qq.com"
    - "localhost.sec.qq.com"
    - "+.in-addr.arpa"
    - "+.ip6.arpa"
    - "time.*.com"
    - "time.*.gov"
    - "pool.ntp.org"
    - "localhost.work.weixin.qq.com"
  default-nameserver: ["223.5.5.5", "119.29.29.29"]
  nameserver:
    - "https://1.1.1.1/dns-query"
    - "https://8.8.8.8/dns-query"
  proxy-server-nameserver:
    - "https://223.5.5.5/dns-query"
    - "https://doh.pub/dns-query"

proxies:
- name: vless-reality-vision-$hostname               
  type: vless
  server: $server_ipcl                           
  port: $vl_port                                
  uuid: $uuid   
  network: tcp
  udp: true
  tls: true
  flow: xtls-rprx-vision
  servername: $vl_name                 
  reality-opts: 
    public-key: $public_key    
    short-id: $short_id                      
  client-fingerprint: chrome                  

- name: vmess-ws-$hostname                         
  type: vmess
  server: $vmadd_local                        
  port: $vm_port                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: $tls
  network: ws
  servername: $vm_name                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $vm_name                     

- name: hysteria2-$hostname                            
  type: hysteria2                                      
  server: $cl_hy2_ip                               
  port: $hy2_port
  ports: $cmhy2pt
  password: $uuid                          
  alpn:
    - h3
  sni: $hy2_name                               
  skip-cert-verify: $hy2_ins
  fast-open: true

- name: tuic5-$hostname                            
  server: $cl_tu5_ip                      
  port: $tu5_port                                    
  type: tuic
  uuid: $uuid       
  password: $uuid   
  alpn: [h3]
  disable-sni: $tu5_ins
  reduce-rtt: true
  udp-relay-mode: native
  congestion-controller: bbr
  sni: $tu5_name                                
  skip-cert-verify: $tu5_ins
EOF
}

tls=$(sb_share_json | jq -r '.inbounds[1].tls.enabled')
if ps -ef 2>/dev/null | grep -q '[c]loudflared.*run' && ps -ef 2>/dev/null | grep "[l]ocalhost:$(sb_share_json | jq -r '.inbounds[1].listen_port')" >/dev/null 2>&1 && [ "$tls" = "false" ]; then
cat > /etc/s-box/sbox.json <<EOF
$(sball)
$(sbany2)
{
            "server": "$vmadd_argo",
            "server_port": 443,
            "tag": "vmess-tls-argo固定-$hostname",
            "tls": {
                "enabled": true,
                "server_name": "$argogd",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argogd"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
{
            "server": "$vmadd_argo",
            "server_port": 8880,
            "tag": "vmess-argo固定-$hostname",
            "tls": {
                "enabled": false,
                "server_name": "$argogd",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argogd"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
{
            "server": "$vmadd_argo",
            "server_port": 443,
            "tag": "vmess-tls-argo临时-$hostname",
            "tls": {
                "enabled": true,
                "server_name": "$argo",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argo"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
{
            "server": "$vmadd_argo",
            "server_port": 8880,
            "tag": "vmess-argo临时-$hostname",
            "tls": {
                "enabled": false,
                "server_name": "$argo",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argo"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
        {
            "tag": "proxy",
            "type": "selector",
			"default": "auto",
            "outbounds": [
        "auto",
        "vless-$hostname",
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname",
$(sbany1)
        "vmess-tls-argo固定-$hostname",
        "vmess-argo固定-$hostname",
        "vmess-tls-argo临时-$hostname",
        "vmess-argo临时-$hostname"
            ]
        },
        {
            "tag": "auto",
            "type": "urltest",
            "outbounds": [
        "vless-$hostname",
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname",
$(sbany1)
        "vmess-tls-argo固定-$hostname",
        "vmess-argo固定-$hostname",
        "vmess-tls-argo临时-$hostname",
        "vmess-argo临时-$hostname"
            ],
            "url": "http://www.gstatic.com/generate_204",
            "interval": "10m",
            "tolerance": 30,
            "idle_timeout": "30m"
        },
        {
            "type": "direct",
            "tag": "direct"
        }
    ]
}
EOF

cat > /etc/s-box/clmi.yaml <<EOF
$(clall)

$(clany2)

- name: vmess-tls-argo固定-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 443                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: true
  network: ws
  servername: $argogd                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argogd


- name: vmess-argo固定-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 8880                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: false
  network: ws
  servername: $argogd                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argogd

- name: vmess-tls-argo临时-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 443                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: true
  network: ws
  servername: $argo                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argo

- name: vmess-argo临时-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 8880                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: false
  network: ws
  servername: $argo                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argo 

proxy-groups:
- name: 负载均衡
  type: load-balance
  url: https://www.gstatic.com/generate_204
  interval: 300
  strategy: round-robin
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo固定-$hostname
    - vmess-argo固定-$hostname
    - vmess-tls-argo临时-$hostname
    - vmess-argo临时-$hostname

- name: 自动选择
  type: url-test
  url: https://www.gstatic.com/generate_204
  interval: 300
  tolerance: 50
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo固定-$hostname
    - vmess-argo固定-$hostname
    - vmess-tls-argo临时-$hostname
    - vmess-argo临时-$hostname
    
- name: 🌍选择代理节点
  type: select
  proxies:
    - 负载均衡                                         
    - 自动选择
    - DIRECT
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo固定-$hostname
    - vmess-argo固定-$hostname
    - vmess-tls-argo临时-$hostname
    - vmess-argo临时-$hostname
rules:
  - GEOIP,LAN,DIRECT
  - GEOSITE,CN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,🌍选择代理节点
EOF

elif ! ps -ef 2>/dev/null | grep -q '[c]loudflared.*run' && ps -ef 2>/dev/null | grep "[l]ocalhost:$(sb_share_json | jq -r '.inbounds[1].listen_port')" >/dev/null 2>&1 && [ "$tls" = "false" ]; then
cat > /etc/s-box/sbox.json <<EOF
$(sball)
$(sbany2)
{
            "server": "$vmadd_argo",
            "server_port": 443,
            "tag": "vmess-tls-argo临时-$hostname",
            "tls": {
                "enabled": true,
                "server_name": "$argo",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argo"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
{
            "server": "$vmadd_argo",
            "server_port": 8880,
            "tag": "vmess-argo临时-$hostname",
            "tls": {
                "enabled": false,
                "server_name": "$argo",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argo"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
        {
            "tag": "proxy",
            "type": "selector",
			"default": "auto",
            "outbounds": [
        "auto",
        "vless-$hostname",
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname",
$(sbany1)
        "vmess-tls-argo临时-$hostname",
        "vmess-argo临时-$hostname"
            ]
        },
        {
            "tag": "auto",
            "type": "urltest",
            "outbounds": [
        "vless-$hostname",
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname",
$(sbany1)
        "vmess-tls-argo临时-$hostname",
        "vmess-argo临时-$hostname"
            ],
            "url": "http://www.gstatic.com/generate_204",
            "interval": "10m",
            "tolerance": 30,
            "idle_timeout": "30m"
        },
        {
            "type": "direct",
            "tag": "direct"
        }
    ]
}
EOF

cat > /etc/s-box/clmi.yaml <<EOF
$(clall)








$(clany2)

- name: vmess-tls-argo临时-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 443                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: true
  network: ws
  servername: $argo                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argo

- name: vmess-argo临时-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 8880                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: false
  network: ws
  servername: $argo                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argo 

proxy-groups:
- name: 负载均衡
  type: load-balance
  url: https://www.gstatic.com/generate_204
  interval: 300
  strategy: round-robin
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo临时-$hostname
    - vmess-argo临时-$hostname

- name: 自动选择
  type: url-test
  url: https://www.gstatic.com/generate_204
  interval: 300
  tolerance: 50
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo临时-$hostname
    - vmess-argo临时-$hostname
    
- name: 🌍选择代理节点
  type: select
  proxies:
    - 负载均衡                                         
    - 自动选择
    - DIRECT
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo临时-$hostname
    - vmess-argo临时-$hostname
rules:
  - GEOIP,LAN,DIRECT
  - GEOSITE,CN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,🌍选择代理节点
EOF

elif ps -ef 2>/dev/null | grep -q '[c]loudflared.*run' && ! ps -ef 2>/dev/null | grep "[l]ocalhost:$(sb_share_json | jq -r '.inbounds[1].listen_port')" >/dev/null 2>&1 && [ "$tls" = "false" ]; then
cat > /etc/s-box/sbox.json <<EOF
$(sball)
$(sbany2)
{
            "server": "$vmadd_argo",
            "server_port": 443,
            "tag": "vmess-tls-argo固定-$hostname",
            "tls": {
                "enabled": true,
                "server_name": "$argogd",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argogd"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
{
            "server": "$vmadd_argo",
            "server_port": 8880,
            "tag": "vmess-argo固定-$hostname",
            "tls": {
                "enabled": false,
                "server_name": "$argogd",
                "insecure": false,
                "utls": {
                    "enabled": true,
                    "fingerprint": "chrome"
                }
            },
            "transport": {
                "headers": {
                    "Host": [
                        "$argogd"
                    ]
                },
                "path": "$ws_path",
                "type": "ws"
            },
            "type": "vmess",
            "security": "auto",
            "uuid": "$uuid"
        },
        {
            "tag": "proxy",
            "type": "selector",
			"default": "auto",
            "outbounds": [
        "auto",
        "vless-$hostname",
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname",
$(sbany1)
        "vmess-tls-argo固定-$hostname",
        "vmess-argo固定-$hostname"
            ]
        },
        {
            "tag": "auto",
            "type": "urltest",
            "outbounds": [
        "vless-$hostname",
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname",
$(sbany1)
        "vmess-tls-argo固定-$hostname",
        "vmess-argo固定-$hostname"
            ],
            "url": "http://www.gstatic.com/generate_204",
            "interval": "10m",
            "tolerance": 30,
            "idle_timeout": "30m"
        },
        {
            "type": "direct",
            "tag": "direct"
        }
    ]
}
EOF

cat > /etc/s-box/clmi.yaml <<EOF
$(clall)






$(clany2)

- name: vmess-tls-argo固定-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 443                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: true
  network: ws
  servername: $argogd                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argogd

- name: vmess-argo固定-$hostname                         
  type: vmess
  server: $vmadd_argo                        
  port: 8880                                     
  uuid: $uuid       
  alterId: 0
  cipher: auto
  udp: true
  tls: false
  network: ws
  servername: $argogd                    
  ws-opts:
    path: "$ws_path"                             
    headers:
      Host: $argogd

proxy-groups:
- name: 负载均衡
  type: load-balance
  url: https://www.gstatic.com/generate_204
  interval: 300
  strategy: round-robin
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo固定-$hostname
    - vmess-argo固定-$hostname

- name: 自动选择
  type: url-test
  url: https://www.gstatic.com/generate_204
  interval: 300
  tolerance: 50
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo固定-$hostname
    - vmess-argo固定-$hostname
    
- name: 🌍选择代理节点
  type: select
  proxies:
    - 负载均衡                                         
    - 自动选择
    - DIRECT
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    - vmess-tls-argo固定-$hostname
    - vmess-argo固定-$hostname
rules:
  - GEOIP,LAN,DIRECT
  - GEOSITE,CN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,🌍选择代理节点
EOF

else
cat > /etc/s-box/sbox.json <<EOF
$(sball)
$(sbany2)
        {
            "tag": "proxy",
            "type": "selector",
			"default": "auto",
            "outbounds": [
        "auto",
        "vless-$hostname",
$(sbany1)
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname"
            ]
        },
        {
            "tag": "auto",
            "type": "urltest",
            "outbounds": [
        "vless-$hostname",
$(sbany1)
        "vmess-$hostname",
        "hy2-$hostname",
        "tuic5-$hostname"
            ],
            "url": "http://www.gstatic.com/generate_204",
            "interval": "10m",
            "tolerance": 30,
            "idle_timeout": "30m"
        },
        {
            "type": "direct",
            "tag": "direct"
        }
    ]
}
EOF

cat > /etc/s-box/clmi.yaml <<EOF
$(clall)

$(clany2)

proxy-groups:
- name: 负载均衡
  type: load-balance
  url: https://www.gstatic.com/generate_204
  interval: 300
  strategy: round-robin
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)

- name: 自动选择
  type: url-test
  url: https://www.gstatic.com/generate_204
  interval: 300
  tolerance: 50
  proxies:
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
    
- name: 🌍选择代理节点
  type: select
  proxies:
    - 负载均衡                                         
    - 自动选择
    - DIRECT
    - vless-reality-vision-$hostname                              
    - vmess-ws-$hostname
    - hysteria2-$hostname
    - tuic5-$hostname
    $(clany1)
rules:
  - GEOIP,LAN,DIRECT
  - GEOSITE,CN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,🌍选择代理节点
EOF
fi
}

cfargo_ym(){
tls=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.enabled')
if [[ "$tls" = "false" ]]; then
echo
yellow "1：添加或者删除Argo临时隧道"
yellow "2：添加或者删除Argo固定隧道"
yellow "0：返回上层"
readp "请选择【0-2】：" menu
if [ "$menu" = "1" ]; then
cfargo
elif [ "$menu" = "2" ]; then
cfargoym
else
changeserv
fi
else
yellow "因vmess开启了tls，Argo隧道功能不可用" && sleep 2
fi
}

cloudflaredargo(){
local arch digest tmp version=2026.12.0 target=/etc/s-box/cloudflared
case $(uname -m) in
armv7l) arch=arm; digest=df03c66aee487f6b4e51329ae170eb1179ccfd967bf0bca9e992966bc36a04a0;;
aarch64) arch=arm64; digest=113022beb797eb4bb1fa4a32f451aac7ea013dbfad1a55ee22b59c424bf2d373;;
x86_64) arch=amd64; digest=55a73f40dfac9bee4a3bde83d8e8ff9364ba35816c4921adca949dc4fb9ba3ef;;
*) red "当前 CPU 架构不支持安装 cloudflared"; return 1;;
esac
if [[ ! -x $target ]] || ! printf '%s  %s\n' "$digest" "$target" | sha256sum -c - >/dev/null 2>&1; then
    tmp=$(mktemp /etc/s-box/.cloudflared.XXXXXX) || return 1
    if ! curl -q --proto-redir '=https' -fsSL --retry 2 --connect-timeout 10 --max-time 120 -o "$tmp" \
        "https://github.com/cloudflare/cloudflared/releases/download/$version/cloudflared-linux-$arch" ||
        ! printf '%s  %s\n' "$digest" "$tmp" | sha256sum -c - >/dev/null 2>&1 ||
        ! chmod 755 "$tmp" || ! mv -f -- "$tmp" "$target"; then
        rm -f -- "$tmp"
        red "cloudflared $version 下载、校验或安装失败"
        return 1
    fi
fi
green "Argo版本：V$version"
}

cfargoym(){
echo
if [[ -f /etc/s-box/sbargotoken.log && -f /etc/s-box/sbargoym.log ]]; then
green "当前Argo固定隧道域名：$(cat /etc/s-box/sbargoym.log 2>/dev/null)"
green "当前Argo固定隧道Token：$(cat /etc/s-box/sbargotoken.log 2>/dev/null)"
fi
echo
green "请进入Cloudflare官网 --- Zero Trust --- 网络 --- 连接器，创建固定隧道"
yellow "1：重置/设置Argo固定隧道域名"
yellow "2：停止Argo固定隧道"
yellow "0：返回上层"
readp "请选择【0-2】：" menu
if [ "$menu" = "1" ]; then
cloudflaredargo || return 1
readp "输入Argo固定隧道Token: " argotoken
readp "输入Argo固定隧道域名: " argoym
vm_port=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port')
echo
yellow "注意！Zero Trust设置固定隧道URL端口填写Vmess端口：localhost:$vm_port"
echo
pid=$(ps -ef 2>/dev/null | awk '/[c]loudflared.*run/ {print $2}')
[ -n "$pid" ] && kill -9 "$pid" >/dev/null 2>&1
echo
if [[ -n "${argotoken}" && -n "${argoym}" ]]; then
if pidof systemd >/dev/null 2>&1; then
cat > /etc/systemd/system/argo.service <<EOF
[Unit]
Description=argo service
After=network.target
[Service]
Type=simple
NoNewPrivileges=yes
TimeoutStartSec=0
ExecStart=/etc/s-box/cloudflared tunnel --no-autoupdate --edge-ip-version auto --protocol http2 run --token "${argotoken}"
Restart=on-failure
RestartSec=5s
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload >/dev/null 2>&1
systemctl enable argo >/dev/null 2>&1
systemctl start argo >/dev/null 2>&1
elif command -v rc-service >/dev/null 2>&1; then
cat > /etc/init.d/argo <<EOF
#!/sbin/openrc-run
description="argo service"
command="/etc/s-box/cloudflared tunnel"
command_args="--no-autoupdate --edge-ip-version auto --protocol http2 run --token ${argotoken}"
pidfile="/run/argo.pid"
command_background="yes"
depend() {
need net
}
EOF
chmod +x /etc/init.d/argo >/dev/null 2>&1
rc-update add argo default >/dev/null 2>&1
rc-service argo start >/dev/null 2>&1
fi
fi
echo ${argoym} > /etc/s-box/sbargoym.log
echo ${argotoken} > /etc/s-box/sbargotoken.log
argosh=$(cat /etc/s-box/sbargoym.log 2>/dev/null)
sbshare > /dev/null 2>&1
blue "Argo固定隧道设置完成，固定域名：$argosh"
elif [ "$menu" = "2" ]; then
if pidof systemd >/dev/null 2>&1; then
systemctl stop argo >/dev/null 2>&1
systemctl disable argo >/dev/null 2>&1
rm -rf /etc/systemd/system/argo.service
elif command -v rc-service >/dev/null 2>&1; then
rc-service argo stop >/dev/null 2>&1
rc-update del argo default >/dev/null 2>&1
rm -rf /etc/init.d/argo
fi
rm -rf /etc/s-box/vm_ws_argogd.txt
ps -ef 2>/dev/null | grep -q "[l]ocalhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port')" || rm -rf /etc/s-box/cloudflared
sbshare > /dev/null 2>&1
green "Argo固定隧道已停止"
else
cfargo_ym
fi
}

cfargo(){
echo
yellow "1：重置Argo临时隧道域名"
yellow "2：停止Argo临时隧道"
yellow "0：返回上层"
readp "请选择【0-2】：" menu
if [ "$menu" = "1" ]; then
green "请稍等……"
cloudflaredargo || return 1
ps -ef | grep "[l]ocalhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port')" | awk '{print $2}' | xargs kill 2>/dev/null
nohup /etc/s-box/cloudflared tunnel --url http://localhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port') --edge-ip-version auto --no-autoupdate --protocol http2 > /etc/s-box/argo.log 2>&1 &
sleep 20
if [[ -n $(curl -sLm10 https://$(cat /etc/s-box/argo.log 2>/dev/null | grep -a trycloudflare.com | awk 'NR==2{print}' | awk -F// '{print $2}' | awk '{print $1}')/ -I | awk 'NR==1 && /404|400|503/') ]]; then
argo=$(cat /etc/s-box/argo.log 2>/dev/null | grep -a trycloudflare.com | awk 'NR==2{print}' | awk -F// '{print $2}' | awk '{print $1}')
sbshare > /dev/null 2>&1
blue "Argo临时隧道申请成功，域名验证有效：$argo" && sleep 2
if command -v apk >/dev/null 2>&1; then
cat > /etc/local.d/alpineargo.start <<'EOF'
#!/bin/bash
sleep 10
nohup /etc/s-box/cloudflared tunnel --url http://localhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port') --edge-ip-version auto --no-autoupdate --protocol http2 > /etc/s-box/argo.log 2>&1 &
sleep 10
printf "9\n1\n" | bash /usr/bin/sb > /dev/null 2>&1
EOF
chmod +x /etc/local.d/alpineargo.start
rc-update add local default >/dev/null 2>&1
else
crontab -l 2>/dev/null > "$sbcron"
sed -i '/url http/d' "$sbcron"
echo '@reboot sleep 10 && /bin/bash -c "nohup /etc/s-box/cloudflared tunnel --url http://localhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port') --edge-ip-version auto --no-autoupdate --protocol http2 > /etc/s-box/argo.log 2>&1 & sleep 10 && printf \"9\n1\n\" | bash /usr/bin/sb > /dev/null 2>&1"' >> "$sbcron"
crontab "$sbcron" >/dev/null 2>&1
: > "$sbcron"
fi
else
yellow "Argo临时域名验证暂不可用，请稍后再试"
fi
elif [ "$menu" = "2" ]; then
ps -ef | grep "[l]ocalhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port')" | awk '{print $2}' | xargs kill 2>/dev/null
crontab -l 2>/dev/null > "$sbcron"
sed -i '/url http/d' "$sbcron"
crontab "$sbcron" >/dev/null 2>&1
: > "$sbcron"
rm -rf /etc/s-box/vm_ws_argols.txt
ps -ef 2>/dev/null | grep -q '[c]loudflared.*run' || rm -rf /etc/s-box/cloudflared
rm -rf /etc/local.d/alpineargo.start
sbshare > /dev/null 2>&1
green "Argo临时隧道已停止"
else
cfargo_ym
fi
}

instsllsingbox(){
if [[ -f '/etc/systemd/system/sing-box.service' ]]; then
red "已安装Sing-box服务，无法再次安装" && exit
fi
mkdir -p /etc/s-box
chmod 700 /etc/s-box
v6
# 本次安装期间 WARP 状态不变：后面生成节点链接时不再重复检测（原先需再等最多10秒）
sbwarpok=1
# WARP 未开启时，本机公网IP在后台查询，安装完成生成链接时直接使用（原先在最后才查询）
[[ ! $wgcfv4 =~ on|plus && ! $wgcfv6 =~ on|plus ]] && v4v6_start
openyn
sbapiask
inssb
inscertificate
insport
sbcorewait
insuuid
echo
blue "Vless-reality相关key与id将自动生成……"
key_pair=$(/etc/s-box/sing-box generate reality-keypair)
private_key=$(echo "$key_pair" | awk '/PrivateKey/ {print $2}' | tr -d '"')
public_key=$(echo "$key_pair" | awk '/PublicKey/ {print $2}' | tr -d '"')
echo "$public_key" > /etc/s-box/public.key
short_id=$(/etc/s-box/sing-box generate rand --hex 4)
sbgeodb
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green "五、配置 WARP WireGuard 出站账户"
sbwarpprompt || return 1
inssbjsonser
sbservice
sbactive
# 主菜单已获取最新版本号；没有时再下载（加超时，原先无超时，网络不通时会一直卡住）
if [[ -n $latestV ]]; then echo "$latestV" > /etc/s-box/v; else curl -q --proto-redir '=https' -sL --max-time 10 ${sbrepo}/version | awk -F "更新内容" '{print $1}' | head -n 1 > /etc/s-box/v; fi
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
lnsb && blue "Sing-box-yg脚本安装成功，脚本快捷方式：sb" && cronsb
echo
wgcfgo
sbwarpok=
green "正在生成节点链接与订阅配置……"
sbshare > /dev/null 2>&1
sbapido
sbresult
}

# 仅 1.10 内核的 geosite 分流需要规则库（工作目录 /root），安装时后台下载不阻塞；sbgeodb fg 等待下载完成（切换内核后立即重启时使用）
sbgeodb(){
if [[ "$sbnh" == "1.10" && ! -s /root/geosite.db ]]; then
if [[ $1 == fg ]]; then
yellow "下载 1.10 内核分流所需的 geosite/geoip 规则库……"
wget -q -T 30 -O /root/geoip.db https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.db >/dev/null 2>&1
wget -q -T 30 -O /root/geosite.db https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.db >/dev/null 2>&1
else
(wget -q -O /root/geoip.db https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.db
wget -q -O /root/geosite.db https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.db) >/dev/null 2>&1 &
fi
fi
}

# 安装完成：只列出节点链接、订阅地址与 API 对接信息（二维码与完整配置在主菜单 9 查看）
sbresult(){
local f n
echo
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green "安装完成，全部节点链接如下："
for f in vl_reality:Vless-reality vm_ws:Vmess-ws vm_ws_tls:Vmess-ws-tls vm_ws_argols:Vmess-Argo临时 vm_ws_argogd:Vmess-Argo固定 hy2:Hysteria2 tuic5:Tuic5 an:Anytls; do
n=${f#*:}; f=/etc/s-box/${f%%:*}.txt
if [[ -s $f ]]; then
echo
blue "【$n】"
echo -e "${yellow}$(cat "$f")${plain}"
fi
done
if [[ -s /etc/s-box/jhdy.txt ]]; then
echo
blue "【聚合节点 (可直接导入 v2rayN/NekoBox)】"
echo -e "${yellow}$(base64 -w 0 < /etc/s-box/jhdy.txt 2>/dev/null)${plain}"
fi
[[ -f /etc/s-box/sbapi.json ]] && sbapishow
echo
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
blue "节点二维码、Mihomo/Sing-box 客户端配置：主菜单 9 → 1/2 查看；本地IP订阅：主菜单 3 → 8 设置"
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
}

changeym(){
[ -f /root/ygkkkca/ca.log ] && ymzs="$yellow切换为域名证书：$(cat /root/ygkkkca/ca.log 2>/dev/null)$plain" || ymzs="$yellow未申请域名证书，无法切换$plain"
vl_na="正在使用的域名：$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[0].tls.server_name')。$yellow更换符合reality要求的域名，不支持证书域名$plain"
tls=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.enabled')
[[ "$tls" = "false" ]] && vm_na="当前已关闭TLS。$ymzs ${yellow}将开启TLS，Argo隧道将不支持开启${plain}" || vm_na="正在使用的域名证书：$(cat /root/ygkkkca/ca.log 2>/dev/null)。$yellow切换为关闭TLS，Argo隧道将可用$plain"
hy2_sniname=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[2].tls.key_path')
[[ "$hy2_sniname" = '/etc/s-box/private.key' ]] && hy2_na="正在使用自签bing证书。$ymzs" || hy2_na="正在使用的域名证书：$(cat /root/ygkkkca/ca.log 2>/dev/null)。$yellow切换为自签bing证书$plain"
tu5_sniname=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[3].tls.key_path')
[[ "$tu5_sniname" = '/etc/s-box/private.key' ]] && tu5_na="正在使用自签bing证书。$ymzs" || tu5_na="正在使用的域名证书：$(cat /root/ygkkkca/ca.log 2>/dev/null)。$yellow切换为自签bing证书$plain"
an_sniname=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[4].tls.key_path')
[[ "$an_sniname" = '/etc/s-box/private.key' ]] && an_na="正在使用自签bing证书。$ymzs" || an_na="正在使用的域名证书：$(cat /root/ygkkkca/ca.log 2>/dev/null)。$yellow切换为自签bing证书$plain"
echo
green "请选择要切换证书模式的协议"
green "1：vless-reality协议，$vl_na"
if [[ -f /root/ygkkkca/ca.log ]]; then
green "2：vmess-ws协议，$vm_na"
green "3：Hysteria2协议，$hy2_na"
green "4：Tuic5协议，$tu5_na"
if [[ "$sbnh" != "1.10" ]]; then
green "5：Anytls协议，$an_na"
fi
else
red "仅支持选项1 (vless-reality)。因未申请域名证书，vmess-ws、Hysteria-2、Tuic-v5、Anytls的证书切换选项暂不予显示"
fi
green "0：返回上层"
readp "请选择：" menu
if [ "$menu" = "1" ]; then
readp "请输入vless-reality域名 (回车使用apple.com)：" menu
ym_vl_re=${menu:-apple.com}
a=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[0].tls.server_name')
b=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[0].tls.reality.handshake.server')
c=$(cat /etc/s-box/vl_reality.txt | cut -d'=' -f5 | cut -d'&' -f1)
echo $sbfiles | xargs -n1 sed -i "23s/$a/$ym_vl_re/"
echo $sbfiles | xargs -n1 sed -i "27s/$b/$ym_vl_re/"
restartsb && sbshare > /dev/null 2>&1
blue "Vless-reality域名证书更换完毕"
elif [ "$menu" = "2" ]; then
if [ -f /root/ygkkkca/ca.log ]; then
a=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.enabled')
[ "$a" = "true" ] && a_a=false || a_a=true
b=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.server_name')
[ "$b" = "www.bing.com" ] && b_b=$(cat /root/ygkkkca/ca.log) || b_b=$(cat /root/ygkkkca/ca.log)
c=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.certificate_path')
d=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.key_path')
if [ "$d" = '/etc/s-box/private.key' ]; then
c_c='/root/ygkkkca/cert.crt'
d_d='/root/ygkkkca/private.key'
else
c_c='/etc/s-box/cert.pem'
d_d='/etc/s-box/private.key'
fi
echo $sbfiles | xargs -n1 sed -i "55s#$a#$a_a#"
echo $sbfiles | xargs -n1 sed -i "56s#$b#$b_b#"
echo $sbfiles | xargs -n1 sed -i "57s#$c#$c_c#"
echo $sbfiles | xargs -n1 sed -i "58s#$d#$d_d#"
restartsb && sbshare > /dev/null 2>&1
blue "vmess-ws协议域名证书更换完毕"
echo
tls=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.enabled')
vm_port=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port')
blue "当前Vmess-ws(tls)的端口：$vm_port"
[[ "$tls" = "false" ]] && blue "切记：可进入主菜单选项4-2，将Vmess-ws端口更改为任意7个80系端口(80、8080、8880、2052、2082、2086、2095)，可实现CDN优选IP" || blue "切记：可进入主菜单选项4-2，将Vmess-ws-tls端口更改为任意6个443系的端口(443、8443、2053、2083、2087、2096)，可实现CDN优选IP"
echo
else
red "当前未申请域名证书，不可切换。主菜单选择12，执行Acme证书申请" && sleep 2 && sb
fi
elif [ "$menu" = "3" ]; then
if [ -f /root/ygkkkca/ca.log ]; then
c=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[2].tls.certificate_path')
d=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[2].tls.key_path')
if [ "$d" = '/etc/s-box/private.key' ]; then
c_c='/root/ygkkkca/cert.crt'
d_d='/root/ygkkkca/private.key'
else
c_c='/etc/s-box/cert.pem'
d_d='/etc/s-box/private.key'
fi
echo $sbfiles | xargs -n1 sed -i "79s#$c#$c_c#"
echo $sbfiles | xargs -n1 sed -i "80s#$d#$d_d#"
restartsb && sbshare > /dev/null 2>&1
blue "Hysteria2协议域名证书更换完毕"
else
red "当前未申请域名证书，不可切换。主菜单选择12，执行Acme证书申请" && sleep 2 && sb
fi
elif [ "$menu" = "4" ]; then
if [ -f /root/ygkkkca/ca.log ]; then
c=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[3].tls.certificate_path')
d=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[3].tls.key_path')
if [ "$d" = '/etc/s-box/private.key' ]; then
c_c='/root/ygkkkca/cert.crt'
d_d='/root/ygkkkca/private.key'
else
c_c='/etc/s-box/cert.pem'
d_d='/etc/s-box/private.key'
fi
echo $sbfiles | xargs -n1 sed -i "102s#$c#$c_c#"
echo $sbfiles | xargs -n1 sed -i "103s#$d#$d_d#"
restartsb && sbshare > /dev/null 2>&1
blue "Tuic5协议域名证书更换完毕"
else
red "当前未申请域名证书，不可切换。主菜单选择12，执行Acme证书申请" && sleep 2 && sb
fi
elif [ "$menu" = "5" ]; then
if [ -f /root/ygkkkca/ca.log ]; then
c=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[4].tls.certificate_path')
d=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[4].tls.key_path')
if [ "$d" = '/etc/s-box/private.key' ]; then
c_c='/root/ygkkkca/cert.crt'
d_d='/root/ygkkkca/private.key'
else
c_c='/etc/s-box/cert.pem'
d_d='/etc/s-box/private.key'
fi
echo $sbfiles | xargs -n1 sed -i "119s#$c#$c_c#"
echo $sbfiles | xargs -n1 sed -i "120s#$d#$d_d#"
restartsb && sbshare > /dev/null 2>&1
blue "Anytls协议域名证书更换完毕"
else
red "当前未申请域名证书，不可切换。主菜单选择12，执行Acme证书申请" && sleep 2 && sb
fi
else
sb
fi
}

allports(){
read -r vl_port vm_port hy2_port tu5_port an_port <<< "$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '[range(0;5) as $i | (.inbounds[$i].listen_port // "null" | tostring)] | join(" ")')"
local natrules
natrules=$(iptables -t nat -nL --line 2>/dev/null)
hy2_ports=$(echo "$natrules" | grep -w "$hy2_port" | awk '{print $8}' | sed 's/dpts://; s/dpt://' | tr '\n' ',' | sed 's/,$//')
tu5_ports=$(echo "$natrules" | grep -w "$tu5_port" | awk '{print $8}' | sed 's/dpts://; s/dpt://' | tr '\n' ',' | sed 's/,$//')
[[ -n $hy2_ports ]] && hy2zfport="$hy2_ports" || hy2zfport="未添加"
[[ -n $tu5_ports ]] && tu5zfport="$tu5_ports" || tu5zfport="未添加"
}

changeport(){
sbactive
allports
fports(){
readp "\n请输入转发的端口范围 (1000-65535范围内，格式为 小数字:大数字)：" rangeport
if [[ $rangeport =~ ^([1-9][0-9]{3,4}:[1-9][0-9]{3,4})$ ]]; then
b=${rangeport%%:*}
c=${rangeport##*:}
if [[ $b -ge 1000 && $b -le 65535 && $c -ge 1000 && $c -le 65535 && $b -lt $c ]]; then
iptables -t nat -A PREROUTING -p udp --dport $rangeport -j DNAT --to-destination :$port
ip6tables -t nat -A PREROUTING -p udp --dport $rangeport -j DNAT --to-destination :$port
netfilter-persistent save >/dev/null 2>&1
service iptables save >/dev/null 2>&1
blue "已确认转发的端口范围：$rangeport"
else
red "输入的端口范围不在有效范围内" && fports
fi
else
red "输入格式不正确。格式为 小数字:大数字" && fports
fi
echo
}
fport(){
readp "\n请输入一个转发的端口 (1000-65535范围内)：" onlyport
if [[ $onlyport -ge 1000 && $onlyport -le 65535 ]]; then
iptables -t nat -A PREROUTING -p udp --dport $onlyport -j DNAT --to-destination :$port
ip6tables -t nat -A PREROUTING -p udp --dport $onlyport -j DNAT --to-destination :$port
netfilter-persistent save >/dev/null 2>&1
service iptables save >/dev/null 2>&1
blue "已确认转发的端口：$onlyport"
else
blue "输入的端口不在有效范围内" && fport
fi
echo
}

hy2deports(){
allports
hy2_ports=$(echo "$hy2_ports" | sed 's/,/,/g')
IFS=',' read -ra ports <<< "$hy2_ports"
for port in "${ports[@]}"; do
iptables -t nat -D PREROUTING -p udp --dport $port -j DNAT --to-destination :$hy2_port
ip6tables -t nat -D PREROUTING -p udp --dport $port -j DNAT --to-destination :$hy2_port
done
netfilter-persistent save >/dev/null 2>&1
service iptables save >/dev/null 2>&1
}
tu5deports(){
allports
tu5_ports=$(echo "$tu5_ports" | sed 's/,/,/g')
IFS=',' read -ra ports <<< "$tu5_ports"
for port in "${ports[@]}"; do
iptables -t nat -D PREROUTING -p udp --dport $port -j DNAT --to-destination :$tu5_port
ip6tables -t nat -D PREROUTING -p udp --dport $port -j DNAT --to-destination :$tu5_port
done
netfilter-persistent save >/dev/null 2>&1
service iptables save >/dev/null 2>&1
}

allports
green "Vless-reality、Vmess-ws、Anytls仅能更改唯一的端口，vmess-ws注意Argo端口重置"
green "Hysteria2与Tuic5支持更改主端口，也支持增删多个转发端口"
green "Hysteria2支持端口跳跃，且与Tuic5都支持多端口复用"
echo
green "1：Vless-reality协议 ${yellow}端口:$vl_port${plain}"
green "2：Vmess-ws协议 ${yellow}端口:$vm_port${plain}"
green "3：Hysteria2协议 ${yellow}端口:$hy2_port  转发多端口: $hy2zfport${plain}"
green "4：Tuic5协议 ${yellow}端口:$tu5_port  转发多端口: $tu5zfport${plain}"
if [[ "$sbnh" != "1.10" ]]; then
green "5：Anytls协议 ${yellow}端口:$an_port${plain}"
fi
green "0：返回上层"
readp "请选择要变更端口的协议：" menu
if [ "$menu" = "1" ]; then
vlport
echo $sbfiles | xargs -n1 sed -i "14s/$vl_port/$port_vl_re/"
restartsb && sbshare > /dev/null 2>&1
blue "Vless-reality端口更改完成"
sbfwask "tcp/$port_vl_re"
echo
elif [ "$menu" = "5" ]; then
anport
echo $sbfiles | xargs -n1 sed -i "110s/$an_port/$port_an/"
restartsb && sbshare > /dev/null 2>&1
blue "Anytls端口更改完成"
sbfwask "tcp/$port_an"
echo
elif [ "$menu" = "2" ]; then
vmport
echo $sbfiles | xargs -n1 sed -i "41s/$vm_port/$port_vm_ws/"
restartsb && sbshare > /dev/null 2>&1
blue "Vmess-ws端口更改完成"
sbfwask "tcp/$port_vm_ws"
tls=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.enabled')
if [[ "$tls" = "false" ]]; then
blue "切记：如果Argo使用中，临时隧道必须重置，固定隧道的CF设置界面端口必须修改为$port_vm_ws"
else
blue "因TLS已开启，当前Argo隧道已不支持开启"
fi
echo
elif [ "$menu" = "3" ]; then
green "1：更换Hysteria2主端口 (原多端口自动重置删除)"
green "2：添加Hysteria2多端口"
green "3：重置删除Hysteria2多端口"
green "0：返回上层"
readp "请选择【0-3】：" menu
if [ "$menu" = "1" ]; then
if [ -n "$hy2_ports" ]; then
hy2deports
hy2port
echo $sbfiles | xargs -n1 sed -i "67s/$hy2_port/$port_hy2/"
restartsb && sbshare > /dev/null 2>&1
else
hy2port
echo $sbfiles | xargs -n1 sed -i "67s/$hy2_port/$port_hy2/"
restartsb && sbshare > /dev/null 2>&1
fi
blue "Hysteria2端口更改完成"
sbfwask "udp/$port_hy2"
elif [ "$menu" = "2" ]; then
green "1：添加Hysteria2范围端口"
green "2：添加Hysteria2单端口"
green "0：返回上层"
readp "请选择【0-2】：" menu
port=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[2].listen_port')
if [ "$menu" = "1" ]; then
fports && sbshare > /dev/null 2>&1 && changeport
elif [ "$menu" = "2" ]; then
fport && sbshare > /dev/null 2>&1 && changeport
else
changeport
fi
elif [ "$menu" = "3" ]; then
if [ -n "$hy2_ports" ]; then
hy2deports && sbshare > /dev/null 2>&1 && yellow "Hysteria2多端口已删除" && changeport
else
sbshare > /dev/null 2>&1 && yellow "Hysteria2未设置多端口" && changeport
fi
else
changeport
fi

elif [ "$menu" = "4" ]; then
green "1：更换Tuic5主端口 (原多端口自动重置删除)"
green "2：添加Tuic5多端口"
green "3：重置删除Tuic5多端口"
green "0：返回上层"
readp "请选择【0-3】：" menu
if [ "$menu" = "1" ]; then
if [ -n "$tu5_ports" ]; then
tu5deports
tu5port
echo $sbfiles | xargs -n1 sed -i "89s/$tu5_port/$port_tu/"
restartsb && sbshare > /dev/null 2>&1
else
tu5port
echo $sbfiles | xargs -n1 sed -i "89s/$tu5_port/$port_tu/"
restartsb && sbshare > /dev/null 2>&1
fi
blue "Tuic5端口更改完成"
sbfwask "udp/$port_tu"
elif [ "$menu" = "2" ]; then
green "1：添加Tuic5范围端口"
green "2：添加Tuic5单端口"
green "0：返回上层"
readp "请选择【0-2】：" menu
port=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[3].listen_port')
if [ "$menu" = "1" ]; then
fports && sbshare > /dev/null 2>&1 && changeport
elif [ "$menu" = "2" ]; then
fport && sbshare > /dev/null 2>&1 && changeport
else
changeport
fi
elif [ "$menu" = "3" ]; then
if [ -n "$tu5_ports" ]; then
tu5deports && sbshare > /dev/null 2>&1 && yellow "Tuic5多端口已删除" && changeport
else
sbshare > /dev/null 2>&1 && yellow "Tuic5未设置多端口" && changeport
fi
else
changeport
fi
else
sb
fi
}

changeuuid(){
echo
olduuid=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[0].users[0].uuid')
oldvmpath=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].transport.path')
green "全协议的uuid (密码)：$olduuid"
green "Vmess的path路径：$oldvmpath"
echo
yellow "1：自定义全协议的uuid (密码)"
yellow "2：自定义Vmess的path路径"
yellow "0：返回上层"
readp "请选择【0-2】：" menu
if [ "$menu" = "1" ]; then
readp "输入uuid，必须是uuid格式，不懂就回车(重置并随机生成uuid)：" menu
if [ -z "$menu" ]; then
uuid=$(/etc/s-box/sing-box generate uuid)
elif [[ $menu =~ ^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$ ]]; then
uuid=$menu
else
red "uuid格式错误：$menu" && sleep 2 && changeuuid && return
fi
echo $sbfiles | xargs -n1 sed -i "s/$olduuid/$uuid/g"
restartsb && sbshare > /dev/null 2>&1
blue "已确认uuid (密码)：${uuid}" 
blue "已确认Vmess的path路径：$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].transport.path')"
elif [ "$menu" = "2" ]; then
readp "输入Vmess的path路径，回车表示不变：" menu
if [ -z "$menu" ]; then
echo
else
vmpath=$menu
echo $sbfiles | xargs -n1 sed -i "50s#$oldvmpath#$vmpath#g"
restartsb && sbshare > /dev/null 2>&1
fi
blue "已确认Vmess的path路径：$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].transport.path')"
else
changeserv
fi
}

changeip(){
if [[ "$sbnh" == "1.10" ]]; then
v4v6
chip(){
rpip=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.outbounds[0].domain_strategy')
sed -i "111s/$rpip/$rrpip/g" /etc/s-box/sb10.json
cp /etc/s-box/sb10.json /etc/s-box/sb.json
restartsb
}
readp "1. IPV4优先\n2. IPV6优先\n3. 仅IPV4\n4. 仅IPV6\n请选择：" choose
if [[ $choose == "1" && -n $v4 ]]; then
rrpip="prefer_ipv4" && chip && v4_6="IPV4优先($v4)"
elif [[ $choose == "2" && -n $v6 ]]; then
rrpip="prefer_ipv6" && chip && v4_6="IPV6优先($v6)"
elif [[ $choose == "3" && -n $v4 ]]; then
rrpip="ipv4_only" && chip && v4_6="仅IPV4($v4)"
elif [[ $choose == "4" && -n $v6 ]]; then
rrpip="ipv6_only" && chip && v4_6="仅IPV6($v6)"
else 
red "当前不存在你选择的IPV4/IPV6地址，或者输入错误" && changeip
fi
blue "当前已更换的IP优先级：${v4_6}" && sb
else
red "仅支持1.10.7内核可用" && exit
fi
}

tgsbshow(){
gitlabsafe
echo
yellow "1：重置/设置Telegram机器人的Token、用户ID"
yellow "0：返回上层"
readp "请选择【0-1】：" menu
if [ "$menu" = "1" ]; then
rm -rf /etc/s-box/sbtg.sh
readp "输入Telegram机器人Token: " token
telegram_token=$token
readp "输入Telegram机器人用户ID: " userid
telegram_id=$userid
# 参数会写入以 root 运行的推送脚本，必须校验格式
if [[ ! $telegram_token =~ ^[0-9]{5,}:[A-Za-z0-9_-]{20,}$ ]]; then
red "Token格式错误（形如 123456789:AAxxxx）" && tgsbshow && return
fi
if [[ ! $telegram_id =~ ^-?[0-9]{3,20}$ ]]; then
red "用户ID格式错误（应为数字）" && tgsbshow && return
fi
echo '#!/bin/bash
export LANG=en_US.UTF-8
sbnh=$(/etc/s-box/sing-box version 2>/dev/null | awk '/version/{print $NF}' 2>/dev/null | cut -d '.' -f 1,2)
total_lines=$(wc -l < /etc/s-box/clmi.yaml)
half=$((total_lines / 2))
head -n $half /etc/s-box/clmi.yaml > /etc/s-box/clash_meta_client1.txt
tail -n +$((half + 1)) /etc/s-box/clmi.yaml > /etc/s-box/clash_meta_client2.txt

total_lines=$(wc -l < /etc/s-box/sbox.json)
quarter=$((total_lines / 4))
head -n $quarter /etc/s-box/sbox.json > /etc/s-box/sing_box_client1.txt
tail -n +$((quarter + 1)) /etc/s-box/sbox.json | head -n $quarter > /etc/s-box/sing_box_client2.txt
tail -n +$((2 * quarter + 1)) /etc/s-box/sbox.json | head -n $quarter > /etc/s-box/sing_box_client3.txt
tail -n +$((3 * quarter + 1)) /etc/s-box/sbox.json > /etc/s-box/sing_box_client4.txt

m1=$(cat /etc/s-box/vl_reality.txt 2>/dev/null)
m2=$(cat /etc/s-box/vm_ws.txt 2>/dev/null)
m3=$(cat /etc/s-box/vm_ws_argols.txt 2>/dev/null)
m3_5=$(cat /etc/s-box/vm_ws_argogd.txt 2>/dev/null)
m4=$(cat /etc/s-box/vm_ws_tls.txt 2>/dev/null)
m5=$(cat /etc/s-box/hy2.txt 2>/dev/null)
m6=$(cat /etc/s-box/tuic5.txt 2>/dev/null)
m7=$(cat /etc/s-box/sing_box_client1.txt 2>/dev/null)
m7_5=$(cat /etc/s-box/sing_box_client2.txt 2>/dev/null)
m7_5_5=$(cat /etc/s-box/sing_box_client3.txt 2>/dev/null)
m7_5_5_5=$(cat /etc/s-box/sing_box_client4.txt 2>/dev/null)
m8=$(cat /etc/s-box/clash_meta_client1.txt 2>/dev/null)
m8_5=$(cat /etc/s-box/clash_meta_client2.txt 2>/dev/null)
m9=$(cat /etc/s-box/sing_box_gitlab.txt 2>/dev/null)
m10=$(cat /etc/s-box/clash_meta_gitlab.txt 2>/dev/null)
m11=$(cat /etc/s-box/jhsub.txt 2>/dev/null)
m12=$(cat /etc/s-box/an.txt 2>/dev/null)
message_text_m1=$(echo "$m1")
message_text_m2=$(echo "$m2")
message_text_m3=$(echo "$m3")
message_text_m3_5=$(echo "$m3_5")
message_text_m4=$(echo "$m4")
message_text_m5=$(echo "$m5")
message_text_m6=$(echo "$m6")
message_text_m7=$(echo "$m7")
message_text_m7_5=$(echo "$m7_5")
message_text_m7_5_5=$(echo "$m7_5_5")
message_text_m7_5_5_5=$(echo "$m7_5_5_5")
message_text_m8=$(echo "$m8")
message_text_m8_5=$(echo "$m8_5")
message_text_m9=$(echo "$m9")
message_text_m10=$(echo "$m10")
message_text_m11=$(echo "$m11")
message_text_m12=$(echo "$m12")
MODE=HTML
URL="https://api.telegram.org/bottelegram_token/sendMessage"
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Vless-reality-vision 分享链接 】：支持v2rayng、nekobox "$'"'"'\n\n'"'"'"${message_text_m1}")
if [[ -f /etc/s-box/vm_ws.txt ]]; then
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Vmess-ws 分享链接 】：支持v2rayng、nekobox "$'"'"'\n\n'"'"'"${message_text_m2}")
fi
if [[ -f /etc/s-box/vm_ws_argols.txt ]]; then
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Vmess-ws(tls)+Argo临时域名分享链接 】：支持v2rayng、nekobox "$'"'"'\n\n'"'"'"${message_text_m3}")
fi
if [[ -f /etc/s-box/vm_ws_argogd.txt ]]; then
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Vmess-ws(tls)+Argo固定域名分享链接 】：支持v2rayng、nekobox "$'"'"'\n\n'"'"'"${message_text_m3_5}")
fi
if [[ -f /etc/s-box/vm_ws_tls.txt ]]; then
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Vmess-ws-tls 分享链接 】：支持v2rayng、nekobox "$'"'"'\n\n'"'"'"${message_text_m4}")
fi
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Hysteria-2 分享链接 】：支持v2rayng、nekobox "$'"'"'\n\n'"'"'"${message_text_m5}")
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Tuic-v5 分享链接 】：支持nekobox "$'"'"'\n\n'"'"'"${message_text_m6}")
if [[ "$sbnh" != "1.10" ]]; then
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Anytls 分享链接 】：仅最新内核可用 "$'"'"'\n\n'"'"'"${message_text_m12}")
fi
if [[ -f /etc/s-box/sing_box_gitlab.txt ]]; then
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Sing-box 订阅链接 】：支持SFA、SFW、SFI "$'"'"'\n\n'"'"'"${message_text_m9}")
else
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Sing-box 配置文件(4段) 】：支持SFA、SFW、SFI "$'"'"'\n\n'"'"'"${message_text_m7}")
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=${message_text_m7_5}")
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=${message_text_m7_5_5}")
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=${message_text_m7_5_5_5}")
fi

if [[ -f /etc/s-box/clash_meta_gitlab.txt ]]; then
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Mihomo 订阅链接 】：支持Mihomo相关客户端 "$'"'"'\n\n'"'"'"${message_text_m10}")
else
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 Mihomo 配置文件(2段) 】：支持Mihomo相关客户端 "$'"'"'\n\n'"'"'"${message_text_m8}")
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=${message_text_m8_5}")
fi
res=$(timeout 20s curl -s -X POST $URL -d chat_id=telegram_id  -d parse_mode=${MODE} --data-urlencode "text=🚀【 聚合节点 】：支持nekobox "$'"'"'\n\n'"'"'"${message_text_m11}")

if [ $? == 124 ];then
echo TG_api请求超时,请检查网络是否重启完成并是否能够访问TG
fi
resSuccess=$(echo "$res" | jq -r ".ok")
if [[ $resSuccess = "true" ]]; then
echo "TG推送成功";
else
echo "TG推送失败，请检查TG机器人Token和ID";
fi
' > /etc/s-box/sbtg.sh
sed -i "s/telegram_token/$telegram_token/g" /etc/s-box/sbtg.sh
sed -i "s/telegram_id/$telegram_id/g" /etc/s-box/sbtg.sh
green "设置完成！请确保TG机器人已处于激活状态！"
tgnotice
else
changeserv
fi
}

tgnotice(){
gitlabsafe
if [[ -f /etc/s-box/sbtg.sh ]]; then
green "请稍等5秒，TG机器人准备推送……"
sbshare > /dev/null 2>&1
bash /etc/s-box/sbtg.sh
else
yellow "未设置TG通知功能"
fi
exit
}

changeserv(){
sbactive
echo
green "Sing-box配置变更选择如下:"
readp "1：更换Reality域名伪装地址、切换自签证书与Acme域名证书、开关TLS\n2：更换全协议UUID(密码)、Vmess-Path路径\n3：设置Argo临时隧道、固定隧道\n4：切换IPV4或IPV6的代理优先级 (仅 1.10.7 内核可用)\n5：设置Telegram推送节点通知\n6：更换Warp-wireguard出站账户\n7：设置Gitlab订阅分享链接\n8：设置本地IP订阅分享链接\n9：设置所有Vmess节点的CDN优选地址\n0：返回上层\n请选择【0-9】：" menu
if [ "$menu" = "1" ];then
changeym
elif [ "$menu" = "2" ];then
changeuuid
elif [ "$menu" = "3" ];then
cfargo_ym
elif [ "$menu" = "4" ];then
changeip
elif [ "$menu" = "5" ];then
tgsbshow
elif [ "$menu" = "6" ];then
changewg
elif [ "$menu" = "7" ];then
gitlabsub
elif [ "$menu" = "8" ];then
ipsub
elif [ "$menu" = "9" ];then
vmesscfadd
else 
sb
fi
}

sbsubtokenok(){
[[ -n $1 && $1 != . && $1 != .. && $1 != */* && $1 != *\\* && $1 != *[[:cntrl:]]* ]]
}

ipsub(){
subtokenipsub(){
local token_stage oldsubtoken token_moved=0
if [[ -L /root/websbox || ( -e /root/websbox && ! -d /root/websbox ) ]]; then
red "订阅根目录不能使用符号链接，请检查本地订阅目录"
return 1
fi
echo
readp "输入订阅链接路径密码（回车表示使用当前UUID）：" menu
if [ -z "$menu" ]; then
subtoken=$(sb_share_json /etc/s-box/sb.json | jq -er '.inbounds[0].users[0].uuid | select(type == "string" and length > 0)') || {
red "无法读取当前UUID，请检查配置或输入订阅路径密码"
return 1
}
else
subtoken="$menu"
fi
if ! sbsubtokenok "$subtoken"; then
red "订阅路径密码须为非空的单个目录名，不能含斜线、控制字符或使用点目录"
return 1
fi
oldsubtoken=''
if [[ -e /etc/s-box/subtoken.log ]]; then
oldsubtoken=$(cat /etc/s-box/subtoken.log 2>/dev/null) || return 1
fi
if [[ -n $oldsubtoken ]] && ! sbsubtokenok "$oldsubtoken"; then
red "已保存的订阅路径无效，请先卸载本地IP订阅再重新安装"
return 1
fi
if [[ -n $oldsubtoken && ( -L /root/websbox/"$oldsubtoken" || ( -e /root/websbox/"$oldsubtoken" && ! -d /root/websbox/"$oldsubtoken" ) ) ]]; then
red "已保存的订阅路径被符号链接或普通文件占用，请先卸载本地IP订阅再重新安装"
return 1
fi
if [[ $subtoken != "$oldsubtoken" && ( -e /root/websbox/"$subtoken" || -L /root/websbox/"$subtoken" ) ]]; then
red "新的订阅路径已被占用，请更换路径密码或先卸载本地IP订阅"
return 1
fi
token_stage=$(mktemp /etc/s-box/.subtoken.XXXXXXXX) || return 1
if ! printf '%s\n' "$subtoken" > "$token_stage"; then
rm -f -- "$token_stage"
return 1
fi
if [[ -n $oldsubtoken && $oldsubtoken != "$subtoken" && -d /root/websbox/"$oldsubtoken" ]]; then
if ! mv -T -- /root/websbox/"$oldsubtoken" /root/websbox/"$subtoken"; then
rm -f -- "$token_stage"
return 1
fi
token_moved=1
fi
if ! mv -f -- "$token_stage" /etc/s-box/subtoken.log; then
if [[ $token_moved == 1 ]] && ! mv -T -- /root/websbox/"$subtoken" /root/websbox/"$oldsubtoken"; then
red "订阅路径回滚失败，请检查本地订阅目录并卸载重装"
fi
rm -f -- "$token_stage"
return 1
fi
green "订阅链接路径密码：$(cat /etc/s-box/subtoken.log 2>/dev/null)"
}
subportipsub(){
echo
readp "输入未被占用且可用的订阅链接端口（回车表示随机端口）：" menu
if [ -z "$menu" ]; then
subport=$(shuf -i 10000-65535 -n 1)
elif sbportok "$menu"; then
subport=$((10#$menu))
else
red "端口格式错误，请输入1-65535之间的数字" && subportipsub && return
fi
echo $subport > /etc/s-box/subport.log
green "订阅链接端口：$(cat /etc/s-box/subport.log 2>/dev/null)"
}
echo
yellow "1：重置安装本地IP订阅链接"
yellow "2：更换订阅链接路径密码"
yellow "3：更换订阅链接端口"
yellow "4：卸载本地IP订阅链接"
yellow "0：返回上层"
readp "请选择【0-4】：" menu
if [ "$menu" = "1" ]; then
subtokenipsub && subportipsub || return 1
elif [ "$menu" = "2" ];then
subtokenipsub || return 1
elif [ "$menu" = "3" ];then
subportipsub
elif [ "$menu" = "4" ];then
kill -15 $(pgrep -f 'websbox' 2>/dev/null) >/dev/null 2>&1
crontab -l 2>/dev/null > "$sbcron"
sed -i '/websbox/d' "$sbcron"
crontab "$sbcron" >/dev/null 2>&1
: > "$sbcron"
rm -rf /root/websbox || return 1
rm -f /etc/s-box/subtoken.log || return 1
rm -rf /etc/local.d/alpinesub.start
green "本地IP订阅链接已卸载完成" && sleep 3 && exit
else
changeserv
fi
echo
green "请稍后…………"
local subtoken
subtoken=$(cat /etc/s-box/subtoken.log 2>/dev/null)
if ! sbsubtokenok "$subtoken" || [[ -L /root/websbox || -L /root/websbox/"$subtoken" ]]; then
red "已保存的订阅路径无效，请重新设置订阅链接路径密码"
return 1
fi
kill -15 $(pgrep -f 'websbox' 2>/dev/null) >/dev/null 2>&1
mkdir -p /root/websbox/"$subtoken" || return 1
local subfile
for subfile in clmi.yaml sbox.json jhsub.txt; do
if [[ -d /root/websbox/"$subtoken"/"$subfile" && ! -L /root/websbox/"$subtoken"/"$subfile" ]]; then
red "订阅文件位置被目录占用，请检查本地订阅目录"
return 1
fi
ln -sfn /etc/s-box/"$subfile" /root/websbox/"$subtoken"/"$subfile" || return 1
done
if command -v apk >/dev/null 2>&1; then
busybox-extras httpd -f -p "$(cat /etc/s-box/subport.log 2>/dev/null)" -h /root/websbox > /dev/null 2>&1 &
else
busybox httpd -f -p "$(cat /etc/s-box/subport.log 2>/dev/null)" -h /root/websbox > /dev/null 2>&1 &
fi
sleep 5
if command -v apk >/dev/null 2>&1; then
cat > /etc/local.d/alpinesub.start <<'EOF'
#!/bin/bash
sleep 10
busybox-extras httpd -f -p $(cat /etc/s-box/subport.log 2>/dev/null) -h /root/websbox > /dev/null 2>&1 &
EOF
chmod +x /etc/local.d/alpinesub.start
rc-update add local default >/dev/null 2>&1
else
crontab -l 2>/dev/null > "$sbcron"
sed -i '/websbox/d' "$sbcron"
echo '@reboot sleep 10 && /bin/bash -c "busybox httpd -f -p $(cat /etc/s-box/subport.log 2>/dev/null) -h /root/websbox > /dev/null 2>&1 &"' >> "$sbcron"
crontab "$sbcron" >/dev/null 2>&1
: > "$sbcron"
fi
sbshare > /dev/null 2>&1
sleep 1 && green "本地IP订阅链接已更新完成" && sleep 3 && sb
}

vmesscfadd(){
echo
green "推荐使用稳定的世界大厂或组织的官方CDN域名作为CDN优选地址："
blue "cloudflare-ech.com"
blue "www.visa.com.sg"
blue "www.wto.org"
blue "www.shopify.com"
blue "yg1.ygkkk.dpdns.org (yg1中的1，可换为1-13中任意数字)"
echo
yellow "恢复默认操作：选项1设置为VPS的IP或者解析的域名，选项2设置为www.bing.com或者解析的域名"
echo
yellow "1：自定义Vmess-ws(tls)主协议节点的CDN优选地址"
yellow "2：针对选项1，重置客户端host/sni域名(IP解析到CF上的域名)"
yellow "3：自定义Vmess-ws(tls)-Argo节点的CDN优选地址"
yellow "0：返回上层"
readp "请选择【0-3】：" menu
if [ "$menu" = "1" ]; then
echo
green "请确保VPS的IP已解析到Cloudflare的域名上"
if [[ ! -f /etc/s-box/cfymjx.txt ]] 2>/dev/null; then
readp "输入客户端host/sni域名(IP解析到CF上的域名)：" menu
echo "$menu" > /etc/s-box/cfymjx.txt
fi
echo
readp "输入自定义的优选IP/域名：" menu
echo "$menu" > /etc/s-box/cfvmadd_local.txt
sbshare > /dev/null 2>&1
green "设置成功，选择主菜单9进行节点配置更新" && sleep 2 && vmesscfadd
elif  [ "$menu" = "2" ]; then
rm -rf /etc/s-box/cfymjx.txt
sbshare > /dev/null 2>&1
green "重置成功，可选择1重新设置" && sleep 2 && vmesscfadd
elif  [ "$menu" = "3" ]; then
readp "输入自定义的优选IP/域名：" menu
echo "$menu" > /etc/s-box/cfvmadd_argo.txt
sbshare > /dev/null 2>&1
green "设置成功，选择主菜单9进行节点配置更新" && sleep 2 && vmesscfadd
else
changeserv
fi
}

gitlabsafe(){
local push_token read_token f url
push_token=$(cat /etc/s-box/gitlabtoken.txt 2>/dev/null)
read_token=$(cat /etc/s-box/gitlabreadtoken.txt 2>/dev/null)
for f in sing_box_gitlab.txt clash_meta_gitlab.txt jh_sub_gitlab.txt; do
[[ -f /etc/s-box/$f ]] || continue
url=$(cat "/etc/s-box/$f")
if [[ -z $read_token || $read_token == "$push_token" || ${url##*&private_token=} != "$read_token" ]]; then
rm -f "/etc/s-box/$f"
fi
done
}

gitlabsub(){
echo
green "请确保Gitlab官网上已建立项目，已开启推送功能，已获取访问令牌"
yellow "1：重置/设置Gitlab订阅链接"
yellow "0：返回上层"
readp "请选择【0-1】：" menu
if [ "$menu" = "1" ]; then
cd /etc/s-box
readp "输入登录邮箱: " email
readp "输入推送令牌（write_repository）: " token
readp "输入独立只读个人访问令牌（仅 read_api，可留空停用Gitlab订阅）: " readtoken
if [[ -n $readtoken ]]; then
if [[ $readtoken == "$token" || ! $readtoken =~ ^[A-Za-z0-9_-]{20,}$ ]]; then
red "只读令牌格式错误，且必须与推送令牌不同"; return 1
fi
local token_info
token_info=$(printf 'header = "PRIVATE-TOKEN: %s"\n' "$readtoken" | curl -fsS --max-time 15 --config - https://gitlab.com/api/v4/personal_access_tokens/self) || { red "无法核验只读令牌"; return 1; }
if ! jq -e '.active == true and .revoked == false and (.scopes | length > 0) and ([.scopes[] | select(. != "read_api" and . != "read_user" and . != "read_repository")] | length == 0) and (.scopes | index("read_api") != null)' <<< "$token_info" >/dev/null; then
red "订阅令牌需包含 read_api，且只能具有只读权限"; return 1
fi
fi
printf '%s\n' "$readtoken" > /etc/s-box/gitlabreadtoken.txt
chmod 600 /etc/s-box/gitlabreadtoken.txt
rm -f /etc/s-box/{sing_box_gitlab,clash_meta_gitlab,jh_sub_gitlab}.txt
readp "输入用户名: " userid
readp "输入项目名: " project
echo
green "多台VPS共用一个令牌及项目名，可创建多个分支订阅链接"
green "回车跳过表示不新建，仅使用主分支main订阅链接(首台VPS建议回车跳过)"
readp "新建分支名称: " gitlabml
echo
if [[ -z "$gitlabml" ]]; then
gitlab_ml=''
git_sk=main
rm -rf /etc/s-box/gitlab_ml_ml
else
gitlab_ml=":${gitlabml}"
git_sk="${gitlabml}"
echo "${gitlab_ml}" > /etc/s-box/gitlab_ml_ml
fi
echo "$token" > /etc/s-box/gitlabtoken.txt
rm -rf /etc/s-box/.git
git init >/dev/null 2>&1
git add sbox.json clmi.yaml jhsub.txt >/dev/null 2>&1
git config --global user.email "${email}" >/dev/null 2>&1
git config --global user.name "${userid}" >/dev/null 2>&1
git commit -m "commit_add_$(date +"%F %T")" >/dev/null 2>&1
branches=$(git branch)
if [[ $branches == *master* ]]; then
git branch -m master main >/dev/null 2>&1
fi
git remote add origin https://${token}@gitlab.com/${userid}/${project}.git >/dev/null 2>&1
if [[ $(ls -a | grep '^\.git$') ]]; then
cat > /etc/s-box/gitpush.sh <<EOF
#!/usr/bin/expect
spawn bash -c "git push -f origin main${gitlab_ml}"
expect "Password for 'https://$(cat /etc/s-box/gitlabtoken.txt 2>/dev/null)@gitlab.com':"
send "$(cat /etc/s-box/gitlabtoken.txt 2>/dev/null)\r"
interact
EOF
chmod +x gitpush.sh
./gitpush.sh "git push -f origin main${gitlab_ml}" cat /etc/s-box/gitlabtoken.txt >/dev/null 2>&1
if [[ -n $readtoken ]]; then
echo "https://gitlab.com/api/v4/projects/${userid}%2F${project}/repository/files/sbox.json/raw?ref=${git_sk}&private_token=${readtoken}" > /etc/s-box/sing_box_gitlab.txt
echo "https://gitlab.com/api/v4/projects/${userid}%2F${project}/repository/files/clmi.yaml/raw?ref=${git_sk}&private_token=${readtoken}" > /etc/s-box/clash_meta_gitlab.txt
echo "https://gitlab.com/api/v4/projects/${userid}%2F${project}/repository/files/jhsub.txt/raw?ref=${git_sk}&private_token=${readtoken}" > /etc/s-box/jh_sub_gitlab.txt
else
yellow "未设置只读令牌，Gitlab订阅已停用"
fi
clsbshow
else
yellow "设置Gitlab订阅链接失败，请反馈"
fi
cd
else
changeserv
fi
}

gitlabsubgo(){
gitlabsafe
cd /etc/s-box
if [[ $(ls -a | grep '^\.git$') ]]; then
if [ -f /etc/s-box/gitlab_ml_ml ]; then
gitlab_ml=$(cat /etc/s-box/gitlab_ml_ml)
fi
git rm --cached sbox.json clmi.yaml jhsub.txt >/dev/null 2>&1
git commit -m "commit_rm_$(date +"%F %T")" >/dev/null 2>&1
git add sbox.json clmi.yaml jhsub.txt >/dev/null 2>&1
git commit -m "commit_add_$(date +"%F %T")" >/dev/null 2>&1
chmod +x gitpush.sh
./gitpush.sh "git push -f origin main${gitlab_ml}" cat /etc/s-box/gitlabtoken.txt >/dev/null 2>&1
clsbshow
else
yellow "未设置Gitlab订阅链接"
fi
cd
}

clsbshow(){
gitlabsafe
green "当前Sing-box节点已更新并推送"
green "Sing-box订阅链接如下："
blue "$(cat /etc/s-box/sing_box_gitlab.txt 2>/dev/null)"
echo
green "Sing-box订阅链接二维码如下："
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/sing_box_gitlab.txt 2>/dev/null)"
echo
echo "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
green "当前Mihomo节点配置已更新并推送"
green "Mihomo订阅链接如下："
blue "$(cat /etc/s-box/clash_meta_gitlab.txt 2>/dev/null)"
echo
green "Mihomo订阅链接二维码如下："
qrencode -o - -t ANSIUTF8 "$(cat /etc/s-box/clash_meta_gitlab.txt 2>/dev/null)"
echo
echo "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
green "当前聚合节点配置已更新并推送"
green "订阅链接如下："
blue "$(cat /etc/s-box/jh_sub_gitlab.txt 2>/dev/null)"
echo
yellow "可以在网页上输入订阅链接查看配置内容，如果无配置内容，请自检Gitlab相关设置并重置"
echo
}

sbwarp_reserved(){
local value=$1
[[ $value == \[* ]] || value="[$value]"
jq -ces 'select(length == 1) | .[0] |
    select(type == "array" and length == 3 and all(.[]; type == "number" and floor == . and . >= 0 and . < 256))' \
    <<< "$value" 2>/dev/null
}

sbwarpprompt(){
local choice input key address reserved
while :; do
    yellow "1：自动注册本机 WARP 账户（回车默认）"
    yellow "2：手动输入已有 WARP 账户"
    yellow "0：取消安装"
    readp "请选择【0-2】：" choice || return 1
    case $choice in
        ''|1)
            warpwg && return 0
            yellow "自动注册失败，可以选择手动配置。"
            ;;
        2) break ;;
        0) return 1 ;;
        *) yellow "请输入 0、1 或 2。" ;;
    esac
done

while :; do
    printf '%s' '输入 WARP WireGuard 私钥（输入内容隐藏）：' >&2
    IFS= read -rs key || { printf '\n' >&2; return 1; }
    printf '\n' >&2
    key=${key%$'\r'}
    [[ $key =~ ^[A-Za-z0-9+/]{43}=$ ]] && break
    red "请输入 44 字符的 Base64 WireGuard 私钥。"
done
while :; do
    readp "输入这个 WARP 账户的 IPv6 地址（可带 /128）：" input || return 1
    input=${input%/128}
    if [[ $input =~ ^[0-9A-Fa-f:.]+$ ]] &&
        address=$(python3 -c 'from ipaddress import IPv6Address; import sys; print(IPv6Address(sys.argv[1]))' "$input" 2>/dev/null); then
        break
    fi
    red "请输入有效的 WARP IPv6 地址。"
done
while :; do
    readp "输入 Reserved（例如 1,2,3；账户没有该值时直接回车）：" input || return 1
    reserved=$(sbwarp_reserved "${input:-0,0,0}") && break
    red "Reserved 必须是三个 0 到 255 的整数。"
done
pvk=$key
v6=$address
res=$reserved
green "已录入本机 WARP 账户参数。"
}

warpwg(){
warpcode(){
reg(){
keypair=$(openssl genpkey -algorithm X25519 | openssl pkey -text -noout)
private_key=$(echo "$keypair" | awk '/priv:/{flag=1; next} /pub:/{flag=0} flag' | tr -d '[:space:]' | xxd -r -p | base64)
public_key=$(echo "$keypair" | awk '/pub:/{flag=1} flag' | tr -d '[:space:]' | xxd -r -p | base64)
response=$(curl -sL --tlsv1.3 --connect-timeout 3 --max-time 5 \
-X POST 'https://api.cloudflareclient.com/v0a2158/reg' \
-H 'CF-Client-Version: a-7.21-0721' \
-H 'Content-Type: application/json' \
-d '{
"key": "'"$public_key"'",
"tos": "'"$(date -u +'%Y-%m-%dT%H:%M:%S.000Z')"'"
}')
if [ -z "$response" ]; then
return 1
fi
echo "$response" | python3 -m json.tool 2>/dev/null | sed "/\"account_type\"/i\         \"private_key\": \"$private_key\","
}
reserved(){
reserved_str=$(echo "$warp_info" | grep 'client_id' | cut -d\" -f4)
reserved_hex=$(echo "$reserved_str" | base64 -d | xxd -p)
reserved_dec=$(echo "$reserved_hex" | fold -w2 | while read HEX; do printf '%d ' "0x${HEX}"; done | awk '{print "["$1", "$2", "$3"]"}')
echo -e "{\n    \"reserved_dec\": $reserved_dec,"
echo -e "    \"reserved_hex\": \"0x$reserved_hex\","
echo -e "    \"reserved_str\": \"$reserved_str\"\n}"
}
result() {
echo "$warp_reserved" | grep -P "reserved" | sed "s/ //g" | sed 's/:"/: "/g' | sed 's/:\[/: \[/g' | sed 's/\([0-9]\+\),\([0-9]\+\),\([0-9]\+\)/\1, \2, \3/' | sed 's/^"/    "/g' | sed 's/"$/",/g'
echo "$warp_info" | grep -P "(private_key|public_key|\"v4\": \"172.16.0.2\"|\"v6\": \"2)" | sed "s/ //g" | sed 's/:"/: "/g' | sed 's/^"/    "/g'
echo "}"
}
warp_info=$(reg) 
warp_reserved=$(reserved) 
result
}
local output new_key new_v6 new_reserved
output=$(warpcode)
new_key=$(printf '%s\n' "$output" | sed -n 4p | awk '{print $2}' | tr -d ' "' | sed 's/.$//')
new_v6=$(printf '%s\n' "$output" | sed -n 7p | awk '{print $2}' | tr -d ' "')
new_reserved=$(printf '%s\n' "$output" | sed -n 1p | awk -F":" '{print $NF}' | tr -d ' ' | sed 's/.$//')
if ! [[ $new_key =~ ^[A-Za-z0-9+/]{43}=$ && $new_v6 =~ ^[0-9A-Fa-f:]+$ && $new_v6 == *:* ]] ||
    ! new_reserved=$(sbwarp_reserved "$new_reserved"); then
    red "无法注册新的 WARP 账户。" >&2
    return 1
fi
pvk=$new_key
v6=$new_v6
res=$new_reserved
green "已为本机注册 WARP 账户"

}

changewg(){
[[ "$sbnh" == "1.10" ]] && num=10 || num=11
if [[ "$sbnh" == "1.10" ]]; then
wgipv6=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.outbounds[] | select(.type == "wireguard") | .local_address[1] | split("/")[0]')
wgprkey=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.outbounds[] | select(.type == "wireguard") | .private_key')
wgres=$(sed -n '165s/.*\[\(.*\)\].*/\1/p' /etc/s-box/sb.json)
wgip=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.outbounds[] | select(.type == "wireguard") | .server')
wgpo=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.outbounds[] | select(.type == "wireguard") | .server_port')
else
local warp_info
warp_info=$(sb_share_json /etc/s-box/sb.json | jq -er '
  [.endpoints[]? | select(.type=="wireguard" and .tag=="warp-out")] |
  select(length==1) | .[0] | select((.peers|length)==1) |
  [(.address[1]|split("/")[0]), .private_key, (.peers[0].reserved|join(",")), .peers[0].address, .peers[0].port] | @tsv') ||
    { red "找不到唯一的单对端 warp-out，已保留自定义配置"; return 1; }
IFS=$'\t' read -r wgipv6 wgprkey wgres wgip wgpo <<< "$warp_info"
fi
echo
green "当前warp-wireguard可更换的参数如下："
green "IPV6地址：$wgipv6"
green "Reserved值：$wgres"
green "对端IP：$wgip:$wgpo"
echo
yellow "1：更换warp-wireguard账户"
yellow "0：返回上层"
readp "请选择【0-1】：" menu
if [ "$menu" = "1" ]; then
if [[ $num == 11 ]]; then
local active_eps template_eps
active_eps=$(sb_share_json /etc/s-box/sb.json | jq -ceS '.endpoints | map(if .tag=="warp-out" and .peers[0].allowed_ips==["0.0.0.0/0","::/0"] then del(.peers[0].allowed_ips) else . end)') || return 1
template_eps=$(sb_share_json /etc/s-box/sb11.json | jq -ceS '.endpoints | map(if .tag=="warp-out" and .peers[0].allowed_ips==["0.0.0.0/0","::/0"] then del(.peers[0].allowed_ips) else . end)') || return 1
if [[ $active_eps != "$template_eps" ]]; then
red "活动端点与模板不一致，更换账户会覆盖自定义端点，已取消"
return 1
fi
fi
green "生成新的 WARP 账户，或输入自有账户的参数。"
warpwg || return 1
echo
read -rs -p "输入自定义 Private_key（回车使用新账户）：" menu
printf '\n'
menu=${menu:-$pvk}
[[ $menu =~ ^[A-Za-z0-9+/]{43}=$ ]] || { red "WireGuard 私钥格式错误"; return 1; }
sed -i "163s#$wgprkey#$menu#g" /etc/s-box/sb10.json
sed -i "132s#$wgprkey#$menu#g" /etc/s-box/sb11.json
readp "输入自定义 IPv6 地址（回车使用新账户）：" menu
menu=${menu:-$v6}
sed -i "161s/$wgipv6/$menu/g" /etc/s-box/sb10.json
sed -i "130s/$wgipv6/$menu/g" /etc/s-box/sb11.json
readp "输入 Reserved（数字,数字,数字，回车使用新账户）：" menu
if [[ -z $menu ]]; then
menu=${res:1:-1}
fi
sed -i "165s/$wgres/$menu/g" /etc/s-box/sb10.json
sed -i "142s/$wgres/$menu/g" /etc/s-box/sb11.json
rm -rf /etc/s-box/sb.json
cp /etc/s-box/sb${num}.json /etc/s-box/sb.json
restartsb
green "设置结束"
else
changeserv
fi
}

sbymfl(){
sbport=$(cat /etc/s-box/sbwpph.log 2>/dev/null | awk '{print $3}' | awk -F":" '{print $NF}') 
sbport=${sbport:-'40000'}
resv1=$(curl -sm3 --socks5 localhost:$sbport icanhazip.com)
resv2=$(curl -sm3 -x socks5h://localhost:$sbport icanhazip.com)
if [[ -z $resv1 && -z $resv2 ]]; then
warp_s4_ip='Socks5-IPV4未启动，黑名单模式'
warp_s6_ip='Socks5-IPV6未启动，黑名单模式'
else
warp_s4_ip='Socks5-IPV4可用'
warp_s6_ip='Socks5-IPV6自测'
fi
[[ -n $v4v6done ]] || v4v6
if [[ -z $v4 ]]; then
vps_ipv4='无本地IPV4，黑名单模式'      
vps_ipv6="当前IP：$v6"
elif [[ -n $v4 &&  -n $v6 ]]; then
vps_ipv4="当前IP：$v4"    
vps_ipv6="当前IP：$v6"
else
vps_ipv4="当前IP：$v4"    
vps_ipv6='无本地IPV6，黑名单模式'
fi
unset swg4 swd4 swd6 swg6 ssd4 ssg4 ssd6 ssg6 sad4 sag4 sad6 sag6
# 一次 jq 取出全部分流规则（原来每项单独调用一次 jq）
readarray -t sbfl < <(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.route.rules as $r | range(1;7) as $i | (($r[$i].domain_suffix // []) | join(" ")), (($r[$i].geosite // []) | join(" "))' 2>/dev/null)
wd4=${sbfl[0]}
wg4=${sbfl[1]}
if [[ "$wd4" == "yg_kkk" && ("$wg4" == "yg_kkk" || -z "$wg4") ]]; then
wfl4="${yellow}【warp出站IPV4可用】未分流${plain}"
else
if [[ "$wd4" != "yg_kkk" ]]; then
swd4="$wd4 "
fi
if [[ "$wg4" != "yg_kkk" ]]; then
swg4=$wg4
fi
wfl4="${yellow}【warp出站IPV4可用】已分流：$swd4$swg4${plain} "
fi

wd6=${sbfl[2]}
wg6=${sbfl[3]}
if [[ "$wd6" == "yg_kkk" && ("$wg6" == "yg_kkk"|| -z "$wg6") ]]; then
wfl6="${yellow}【warp出站IPV6自测】未分流${plain}"
else
if [[ "$wd6" != "yg_kkk" ]]; then
swd6="$wd6 "
fi
if [[ "$wg6" != "yg_kkk" ]]; then
swg6=$wg6
fi
wfl6="${yellow}【warp出站IPV6自测】已分流：$swd6$swg6${plain} "
fi

sd4=${sbfl[4]}
sg4=${sbfl[5]}
if [[ "$sd4" == "yg_kkk" && ("$sg4" == "yg_kkk" || -z "$sg4") ]]; then
sfl4="${yellow}【$warp_s4_ip】未分流${plain}"
else
if [[ "$sd4" != "yg_kkk" ]]; then
ssd4="$sd4 "
fi
if [[ "$sg4" != "yg_kkk" ]]; then
ssg4=$sg4
fi
sfl4="${yellow}【$warp_s4_ip】已分流：$ssd4$ssg4${plain} "
fi

sd6=${sbfl[6]}
sg6=${sbfl[7]}
if [[ "$sd6" == "yg_kkk" && ("$sg6" == "yg_kkk" || -z "$sg6") ]]; then
sfl6="${yellow}【$warp_s6_ip】未分流${plain}"
else
if [[ "$sd6" != "yg_kkk" ]]; then
ssd6="$sd6 "
fi
if [[ "$sg6" != "yg_kkk" ]]; then
ssg6=$sg6
fi
sfl6="${yellow}【$warp_s6_ip】已分流：$ssd6$ssg6${plain} "
fi

ad4=${sbfl[8]}
ag4=${sbfl[9]}
if [[ ("$ad4" == "yg_kkk" || -z "$ad4") && ("$ag4" == "yg_kkk" || -z "$ag4") ]]; then
adfl4="${yellow}【$vps_ipv4】未分流${plain}" 
else
if [[ "$ad4" != "yg_kkk" ]]; then
sad4="$ad4 "
fi
if [[ "$ag4" != "yg_kkk" ]]; then
sag4=$ag4
fi
adfl4="${yellow}【$vps_ipv4】已分流：$sad4$sag4${plain} "
fi

ad6=${sbfl[10]}
ag6=${sbfl[11]}
if [[ ("$ad6" == "yg_kkk" || -z "$ad6") && ("$ag6" == "yg_kkk" || -z "$ag6") ]]; then
adfl6="${yellow}【$vps_ipv6】未分流${plain}" 
else
if [[ "$ad6" != "yg_kkk" ]]; then
sad6="$ad6 "
fi
if [[ "$ag6" != "yg_kkk" ]]; then
sag6=$ag6
fi
adfl6="${yellow}【$vps_ipv6】已分流：$sad6$sag6${plain} "
fi
}

changefl(){
sbactive
blue "对所有协议进行统一的域名分流"
blue "为确保分流可用，双栈IP（IPV4/IPV6）分流模式为优先模式"
blue "warp-wireguard默认开启 (选项1与2)"
blue "socks5需要在VPS安装warp官方客户端或者WARP-plus-Socks5-赛风VPN (选项3与4)"
blue "VPS本地出站分流(选项5与6)"
echo
[[ "$sbnh" == "1.10" ]] && blue "当前Sing-box内核支持geosite分流方式" || blue "当前Sing-box内核不支持geosite分流方式，仅支持分流2、3、5、6选项"
echo
yellow "注意："
yellow "一、后缀域名方式只能填域名 (例：谷歌网站填写：google.com googleapis.com)"
yellow "二、geosite方式须填写geosite规则名 (例：奈飞填写netflix ；迪士尼填写disney ；ChatGPT填写openai ；全局且绕过中国填写geolocation-!cn)"
yellow "三、同一个完整域名或者geosite切勿重复分流"
yellow "四、如分流通道中有个别通道无网络，所填分流为黑名单模式，即屏蔽该网站访问"
changef
}

changef(){
[[ "$sbnh" == "1.10" ]] && num=10 || num=11
sbymfl
echo
[[ "$sbnh" != "1.10" ]] && wfl4='暂不支持' sfl6='暂不支持' adfl4='暂不支持' adfl6='暂不支持'
green "1：重置warp-wireguard-ipv4优先分流域名 $wfl4"
green "2：重置warp-wireguard-ipv6优先分流域名 $wfl6"
green "3：重置warp-socks5-ipv4优先分流域名 $sfl4"
green "4：重置warp-socks5-ipv6优先分流域名 $sfl6"
green "5：重置VPS本地ipv4优先分流域名 $adfl4"
green "6：重置VPS本地ipv6优先分流域名 $adfl6"
green "0：返回上层"
echo
readp "请选择：" menu

if [ "$menu" = "1" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "1：使用后缀域名方式\n2：使用geosite方式\n3：返回上层\n请选择：" menu
if [ "$menu" = "1" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-wireguard-ipv4的后缀域名方式的分流通道)：" w4flym
if [ -z "$w4flym" ]; then
w4flym='"yg_kkk"'
else
w4flym="$(echo "$w4flym" | sed 's/ /","/g')"
w4flym="\"$w4flym\""
fi
sed -i "184s/.*/$w4flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
elif [ "$menu" = "2" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-wireguard-ipv4的geosite方式的分流通道)：" w4flym
if [ -z "$w4flym" ]; then
w4flym='"yg_kkk"'
else
w4flym="$(echo "$w4flym" | sed 's/ /","/g')"
w4flym="\"$w4flym\""
fi
sed -i "187s/.*/$w4flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
else
changef
fi
else
yellow "遗憾！当前暂时只支持warp-wireguard-ipv6，如需要warp-wireguard-ipv4，请切换1.10系列内核" && exit
fi

elif [ "$menu" = "2" ]; then
readp "1：使用后缀域名方式\n2：使用geosite方式\n3：返回上层\n请选择：" menu
if [ "$menu" = "1" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-wireguard-ipv6的后缀域名方式的分流通道：" w6flym
if [ -z "$w6flym" ]; then
w6flym='"yg_kkk"'
else
w6flym="$(echo "$w6flym" | sed 's/ /","/g')"
w6flym="\"$w6flym\""
fi
sed -i "193s/.*/$w6flym/" /etc/s-box/sb10.json
sed -i "184s/.*/$w6flym/" /etc/s-box/sb11.json
sed -i "196s/.*/$w6flym/" /etc/s-box/sb11.json
cp /etc/s-box/sb${num}.json /etc/s-box/sb.json
restartsb
changef
elif [ "$menu" = "2" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-wireguard-ipv6的geosite方式的分流通道：" w6flym
if [ -z "$w6flym" ]; then
w6flym='"yg_kkk"'
else
w6flym="$(echo "$w6flym" | sed 's/ /","/g')"
w6flym="\"$w6flym\""
fi
sed -i "196s/.*/$w6flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
else
yellow "遗憾！当前Sing-box内核不支持geosite分流方式。如要支持，请切换1.10系列内核" && exit
fi
else
changef
fi

elif [ "$menu" = "3" ]; then
readp "1：使用后缀域名方式\n2：使用geosite方式\n3：返回上层\n请选择：" menu
if [ "$menu" = "1" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-socks5-ipv4的后缀域名方式的分流通道：" s4flym
if [ -z "$s4flym" ]; then
s4flym='"yg_kkk"'
else
s4flym="$(echo "$s4flym" | sed 's/ /","/g')"
s4flym="\"$s4flym\""
fi
sed -i "202s/.*/$s4flym/" /etc/s-box/sb10.json
sed -i "177s/.*/$s4flym/" /etc/s-box/sb11.json
sed -i "190s/.*/$s4flym/" /etc/s-box/sb11.json
cp /etc/s-box/sb${num}.json /etc/s-box/sb.json
restartsb
changef
elif [ "$menu" = "2" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-socks5-ipv4的geosite方式的分流通道：" s4flym
if [ -z "$s4flym" ]; then
s4flym='"yg_kkk"'
else
s4flym="$(echo "$s4flym" | sed 's/ /","/g')"
s4flym="\"$s4flym\""
fi
sed -i "205s/.*/$s4flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
else
yellow "遗憾！当前Sing-box内核不支持geosite分流方式。如要支持，请切换1.10系列内核" && exit
fi
else
changef
fi

elif [ "$menu" = "4" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "1：使用后缀域名方式\n2：使用geosite方式\n3：返回上层\n请选择：" menu
if [ "$menu" = "1" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-socks5-ipv6的后缀域名方式的分流通道：" s6flym
if [ -z "$s6flym" ]; then
s6flym='"yg_kkk"'
else
s6flym="$(echo "$s6flym" | sed 's/ /","/g')"
s6flym="\"$s6flym\""
fi
sed -i "211s/.*/$s6flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
elif [ "$menu" = "2" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空warp-socks5-ipv6的geosite方式的分流通道：" s6flym
if [ -z "$s6flym" ]; then
s6flym='"yg_kkk"'
else
s6flym="$(echo "$s6flym" | sed 's/ /","/g')"
s6flym="\"$s6flym\""
fi
sed -i "214s/.*/$s6flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
else
changef
fi
else
yellow "遗憾！当前暂时只支持warp-socks5-ipv4，如需要warp-socks5-ipv6，请切换1.10系列内核" && exit
fi

elif [ "$menu" = "5" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "1：使用后缀域名方式\n2：使用geosite方式\n3：返回上层\n请选择：" menu
if [ "$menu" = "1" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空VPS本地ipv4的后缀域名方式的分流通道：" ad4flym
if [ -z "$ad4flym" ]; then
ad4flym='"yg_kkk"'
else
ad4flym="$(echo "$ad4flym" | sed 's/ /","/g')"
ad4flym="\"$ad4flym\""
fi
sed -i "220s/.*/$ad4flym/" /etc/s-box/sb10.json /etc/s-box/sb.json
restartsb
changef
elif [ "$menu" = "2" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "每个域名之间留空格，回车跳过表示重置清空VPS本地ipv4的geosite方式的分流通道：" ad4flym
if [ -z "$ad4flym" ]; then
ad4flym='"yg_kkk"'
else
ad4flym="$(echo "$ad4flym" | sed 's/ /","/g')"
ad4flym="\"$ad4flym\""
fi
sed -i "223s/.*/$ad4flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
else
yellow "遗憾！当前Sing-box内核不支持geosite分流方式。如要支持，请切换1.10系列内核" && exit
fi
else
changef
fi
else
yellow "遗憾！如需要VPS本地ipv4分流，请切换1.10系列内核" && exit
fi

elif [ "$menu" = "6" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "1：使用后缀域名方式\n2：使用geosite方式\n3：返回上层\n请选择：" menu
if [ "$menu" = "1" ]; then
readp "每个域名之间留空格，回车跳过表示重置清空VPS本地ipv6的后缀域名方式的分流通道：" ad6flym
if [ -z "$ad6flym" ]; then
ad6flym='"yg_kkk"'
else
ad6flym="$(echo "$ad6flym" | sed 's/ /","/g')"
ad6flym="\"$ad6flym\""
fi
sed -i "229s/.*/$ad6flym/" /etc/s-box/sb10.json /etc/s-box/sb.json
restartsb
changef
elif [ "$menu" = "2" ]; then
if [[ "$sbnh" == "1.10" ]]; then
readp "每个域名之间留空格，回车跳过表示重置清空VPS本地ipv6的geosite方式的分流通道：" ad6flym
if [ -z "$ad6flym" ]; then
ad6flym='"yg_kkk"'
else
ad6flym="$(echo "$ad6flym" | sed 's/ /","/g')"
ad6flym="\"$ad6flym\""
fi
sed -i "232s/.*/$ad6flym/" /etc/s-box/sb.json /etc/s-box/sb10.json
restartsb
changef
else
yellow "遗憾！当前Sing-box内核不支持geosite分流方式。如要支持，请切换1.10系列内核" && exit
fi
else
changef
fi
else
yellow "遗憾！如需要VPS本地ipv6分流，请切换1.10系列内核" && exit
fi
else
sb
fi
}

restartsb(){
if command -v apk >/dev/null 2>&1; then
rc-service sing-box restart
else
systemctl enable sing-box
systemctl start sing-box
systemctl restart sing-box
fi
}

stclre(){
if [[ ! -f '/etc/s-box/sb.json' ]]; then
red "未正常安装Sing-box" && exit
fi
readp "1：重启\n2：关闭\n请选择：" menu
if [ "$menu" = "1" ]; then
restartsb
sbactive
green "Sing-box服务已重启\n" && sleep 3 && sb
elif [ "$menu" = "2" ]; then
if command -v apk >/dev/null 2>&1; then
rc-service sing-box stop
else
systemctl stop sing-box
systemctl disable sing-box
fi
green "Sing-box服务已关闭\n" && sleep 3 && sb
else
stclre
fi
}

cronsb(){
uncronsb
crontab -l 2>/dev/null > "$sbcron"
echo "0 1 * * * systemctl restart sing-box;rc-service sing-box restart" >> "$sbcron"
echo '*/10 * * * * if command -v python3 >/dev/null 2>&1 && [ -s /etc/s-box/sbagent.py ]; then python3 /etc/s-box/sbagent.py rotate; else f=/etc/s-box/sing-box.log; [ -f $f ] && [ $(wc -c < $f) -gt 10485760 ] && cp -f $f $f.1 && : > $f; fi' >> "$sbcron"
crontab "$sbcron" >/dev/null 2>&1
: > "$sbcron"
}
uncronsb(){
crontab -l 2>/dev/null > "$sbcron"
sed -i '/sing-box/d' "$sbcron"
sed -i '/sbwpph/d' "$sbcron"
sed -i '/url http/d' "$sbcron"
sed -i '/websbox/d' "$sbcron"
sed -i '/sbagent/d' "$sbcron"
crontab "$sbcron" >/dev/null 2>&1
: > "$sbcron"
}

sbupdate_script(){
local url=$1 target=$2 tmp status
tmp=$(mktemp "${target%/*}/.sb.XXXXXX") || return 1
if ! status=$(curl -q --proto-redir '=https' -fsSL --retry 2 --connect-timeout 15 --max-time 120 -w '%{http_code}' -o "$tmp" "$url") ||
   [[ $status != 200 && ! ( $url == file://* && $status == 000 ) ]] || [[ $(head -n 1 "$tmp") != '#!/bin/bash' ]] ||
   ! bash -n "$tmp" || ! chmod 755 "$tmp" || ! mv -f -- "$tmp" "$target"; then
    rm -f -- "$tmp"
    return 1
fi
}

lnsb(){
(
local script_stage agent_stage='' script_backup='' agent_backup=''
local script_published=0 agent_published=0 committed=0 restart_failed=0
script_stage=$(mktemp /usr/bin/.sb-stage.XXXXXX) || exit 1
trap '
if [[ $committed == 0 ]]; then
if [[ $script_published == 1 ]]; then
if [[ -n $script_backup ]]; then mv -f -- "$script_backup" /usr/bin/sb || red "恢复脚本失败，备份保存在 $script_backup"; else rm -f /usr/bin/sb; fi
else rm -f -- "$script_backup"; fi
if [[ $agent_published == 1 ]]; then
if [[ -n $agent_backup ]]; then mv -f -- "$agent_backup" /etc/s-box/sbagent.py || red "恢复代理失败，备份保存在 $agent_backup"; else rm -f /etc/s-box/sbagent.py; fi
else rm -f -- "$agent_backup"; fi
[[ $restart_failed == 0 ]] || sbagentrestart force || red "旧代理重启失败，请检查服务日志"
else
rm -f -- "$script_backup" "$agent_backup"
fi
rm -f -- "$script_stage" "$agent_stage"
' EXIT
sbupdate_script "${sbrepo}/sb.sh" "$script_stage" || exit 1
if [[ -d /etc/s-box ]]; then
agent_stage=$(mktemp /etc/s-box/.sbagent-stage.XXXXXX) || exit 1
sbupdate_agent "${sbrepo}/sbagent.py" "$agent_stage" || exit 1
fi
if [[ -e /usr/bin/sb ]]; then
script_backup=$(mktemp /usr/bin/.sb-backup.XXXXXX) || exit 1
cp -p -- /usr/bin/sb "$script_backup" || exit 1
fi
if [[ -n $agent_stage ]]; then
if [[ -e /etc/s-box/sbagent.py ]]; then
agent_backup=$(mktemp /etc/s-box/.sbagent-backup.XXXXXX) || exit 1
cp -p -- /etc/s-box/sbagent.py "$agent_backup" || exit 1
fi
mv -f -- "$agent_stage" /etc/s-box/sbagent.py || exit 1
agent_published=1
fi
mv -f -- "$script_stage" /usr/bin/sb || exit 1
script_published=1
if [[ $agent_published == 1 ]] && ! sbagentrestart; then
restart_failed=1
exit 1
fi
committed=1
)
}

sbupdate_agent(){
local url=$1 target=$2 tmp status
command -v python3 >/dev/null 2>&1 || return 1
tmp=$(mktemp "${target%/*}/.sbagent.XXXXXX") || return 1
if ! status=$(curl -q --proto-redir '=https' -fsSL --retry 2 --connect-timeout 15 --max-time 120 -w '%{http_code}' -o "$tmp" "$url") ||
   [[ $status != 200 && ! ( $url == file://* && $status == 000 ) ]] ||
   ! python3 -c 'import ast, pathlib, re, sys
module = ast.parse(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
functions = {n.name for n in module.body if isinstance(n, ast.FunctionDef)}
versions = [n.value for n in module.body if isinstance(n, ast.Assign)
            and any(isinstance(t, ast.Name) and t.id == "VERSION" for t in n.targets)]
if len(versions) != 1 or not {"main", "serve"} <= functions:
    sys.exit(1)
version = getattr(versions[0], "value" if sys.version_info >= (3, 8) else "s", None)
if not isinstance(version, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,3}", version):
    sys.exit(1)
compile(module, sys.argv[1], "exec")' "$tmp" >/dev/null 2>&1 ||
   ! chmod 600 "$tmp" || ! mv -f -- "$tmp" "$target"; then
rm -f -- "$tmp"
return 1
fi
}

sbagentrestart(){
if command -v apk >/dev/null 2>&1; then
if [[ ${1:-} == force ]] || rc-service sbagent status >/dev/null 2>&1; then
rc-service sbagent restart >/dev/null 2>&1 || return 1
fi
else
if [[ ${1:-} == force ]] || systemctl is-active sbagent >/dev/null 2>&1; then
systemctl restart sbagent >/dev/null 2>&1 || return 1
fi
fi
return 0
}


upsbyg(){
if [[ ! -f '/usr/bin/sb' ]]; then
red "未正常安装Sing-box-yg" && exit
fi
local version_text target_version
version_text=$(curl -q --proto-redir '=https' -fsSL --max-time 15 "${sbrepo}/version") || { red "读取发布版本失败，未更新脚本"; return 1; }
target_version=${version_text%%$'\n'*}
target_version=${target_version%%更新内容*}
[[ $target_version =~ ^v[0-9]+(\.[0-9]+)+$ ]] || { red "发布版本格式错误，未更新脚本"; return 1; }
lnsb || { red "更新脚本失败，请查看下载或校验错误"; return 1; }
printf '%s\n' "$target_version" > /etc/s-box/v || { red "脚本已替换，记录版本失败"; return 1; }
green "Sing-box-yg安装脚本升级成功" && sleep 5 && sb
}

sbreleasenotes(){
awk -v installed="$1" '
function newer(a, b, an, bn, x, y, i) {
    an = split(substr(a, 2), x, /[.]/)
    bn = split(substr(b, 2), y, /[.]/)
    for (i = 1; i <= an || i <= bn; i++) {
        if (x[i] + 0 != y[i] + 0) return (x[i] + 0) > (y[i] + 0)
    }
    return 0
}
BEGIN {
    sub(/\r$/, "", installed)
    if (installed !~ /^v[0-9]+([.][0-9]+)+$/) exit
}
{
    sub(/\r$/, "")
    if ($0 ~ /^v[0-9]+([.][0-9]+)+[[:blank:]]*更新内容(：|:)?[[:space:]]*$/) {
        version = $0
        sub(/[[:blank:]]*更新内容.*$/, "", version)
        show = newer(version, installed)
    }
    if (show) print
}'
}

lapre(){
if [[ -n $1 && -s $1 ]]; then
json=$(cat "$1")
else
json=$(curl -Ls --max-time 3 https://data.jsdelivr.com/v1/package/gh/SagerNet/sing-box)
fi
if echo "$json"|grep -q '"versions"'; then
latcore=$(echo "$json"|grep -Eo '"[0-9.]+"'|head -n1|tr -d '",')
precore=$(echo "$json"|grep -Eo '"[0-9.]*-[^"]*"'|head -n1|tr -d '",')
else
page=$(curl -Ls --max-time 3 https://github.com/SagerNet/sing-box/releases)
latcore=$(echo "$page"|grep -oE 'tag/v[0-9]+\.[0-9]+\.[0-9]+"'|tr -d '"'|head -n1|cut -d'v' -f2)
precore=$(echo "$page"|grep -oE '/tag/v[0-9.]+-[^"]+'|head -n1|cut -d'v' -f2)
fi
inscore=$(/etc/s-box/sing-box version 2>/dev/null | awk '/version/{print $NF}')
}

# 仅跨越 1.10 边界时切换配置模板。
sbcoreconfig(){
local dir=${SBCORE_DIR:-/etc/s-box}
if [[ $1 == 1.10 && $2 != 1.10.* ]]; then
echo "$dir/sb11.json"
elif [[ $1 != 1.10 && $2 == 1.10.* ]]; then
echo "$dir/sb10.json"
else
echo "$dir/sb.json"
fi
}

# 只读对比。发布正文只按文本显示，禁止终端控制字符。
sbcorecompare(){
local current=$1 target=$2 base=https://github.com/SagerNet/sing-box
sbcorevalid "$target" || { echo "目标版本格式错误"; return 1; }
sbcorevalid "$current" || { echo "无法识别当前内核，目标版本说明：$base/releases/tag/v$target"; return 1; }
printf '当前 v%s → 目标 v%s\n' "$current" "$target"
if [[ $current == "$target" ]]; then echo "已是目标版本"; return 0; fi
[[ $target == *-* ]] && echo "目标为预发布版"
if [[ ( $current == 1.10.* && $target != 1.10.* ) || ( $current != 1.10.* && $target == 1.10.* ) ]]; then
echo "跨越 1.10 配置边界，换核时会切换模板。"
fi
echo "官方对比：$base/compare/v$current...v$target"
echo "目标说明：$base/releases/tag/v$target"
command -v jq >/dev/null || { echo "未安装 jq，请查看官方对比。"; return 0; }
curl -q -fsSL --proto-redir '=https' --max-time 5 --max-filesize 6291456 \
  'https://api.github.com/repos/SagerNet/sing-box/releases?per_page=10' 2>/dev/null |
jq -Rrs --arg cur "$current" --arg dst "$target" '
  def key:
    split("-") as $v | ($v[0]|split(".")|map(tonumber)) +
    (if $v[1] then ($v[1]|split(".")) as $p |
      [({"alpha":0,"beta":1,"rc":2}[$p[0]]),($p[1]|tonumber)] else [3,0] end);
  def brief: split("\n") | map(select(test("^ *[-*] ")) | sub("^ *[-*] ";""))
    | .[:6] | join(" / ") | explode | map(select(.>=32 and (. < 127 or .>159) and (. < 8234 or .>8238) and (. < 8294 or .>8297))) | implode | .[:400];
  (try fromjson catch []) as $raw |
  (if ($raw|type)=="array" then $raw else [] end) as $rows |
  (reduce ($rows[] | objects | select(.draft!=true and (.tag_name|type)=="string" and (.body|type)=="string")) as $r
    ({}; .[$r.tag_name|ltrimstr("v")] = ($r.body|brief))) as $online |
  ($online + {"1.14.11":"常规修复和改进，上游未列出具体项目。","1.15.0-beta.5":"WireGuard 支持按 peer 选对端，allowed_ips 已弃用。Tailscale 支持按引用选出口及自定义 DERP。MASQUE 服务端增加用户路由授权，客户端改用 disable_capsule_context_id。OpenConnect 新增 F5 SAML，Tailcat 的 DERP 配置有变化。","1.15.0-beta.6":"常规修复和改进，上游未列出具体项目。","1.14.9":"iOS 和 tvOS 商店版限制 tun.loopback_address，另有常规修复。","1.14.10":"移除 CCM、OCM 服务，停止提供 32 位桌面客户端。使用这些服务的配置需先迁移。","1.15.0-alpha.17":"Tailscale 依赖更新至 1.106.3。","1.15.0-alpha.18":"支持 Tailscale 端点重新认证，无需先退出登录。","1.15.0-beta.1":"新增 IKEv2 客户端、服务端和 DNS，MASQUE 客户端支持静态隧道地址。","1.15.0-beta.2":"新增 SSTP、VPN 用户独立地址池、网关 MAC 匹配和 TLS 乱序分片，支持 CIDR 绑定地址，推出原生 Windows 客户端。","1.15.0-beta.3":"常规修复和改进，上游未列出具体项目。","1.15.0-beta.4":"新增 HTTP/2、HTTP/3 连接轮换、WireGuard 和 Tailscale 协议识别及 resolve 的 route_only。NaiveProxy 接收窗口设置有变化，quic_session_receive_window 已弃用。"}) as $all |
  ($cur|key) as $a | ($dst|key) as $b |
  ([$a,$b]|sort) as $range |
  (if $a>$b then "降级：以下是回退区间的变更，较新配置可能不兼容。" else "升级：以下是版本区间的变更。" end),
  (if ($rows|length)==0 then "在线记录不可用，仅显示内置摘要。" else "近期发布摘要，可能不完整。" end),
  (if ($all[$dst] // "")=="" then "目标版摘要暂缺，请查阅目标说明。" elif $a>$b then "目标版说明 · "+$all[$dst] else empty end),
  ($all | to_entries | map(select(.key|test("^[0-9]{1,3}([.][0-9]{1,3}){2}(-(alpha|beta|rc)[.][0-9]{1,3})?\\z")) |
    select(.value!="") | .key as $v |
    select(($v|contains("-")|not) or ($cur|startswith(($v|split("-")[0])+"-")) or ($dst|startswith(($v|split("-")[0])+"-"))) |
    select(($v|key)>$range[0] and ($v|key)<=$range[1])) |
    sort_by(.key|key) | reverse | .[:10][] | "  v"+.key+"  "+.value)
' || echo "摘要读取失败，请查看官方对比。"
}

# 同一基础版本按 alpha、beta、rc、正式版排序，避免 sort -V 把正式版排在测试版前。
sbcorekey(){
local rank=3
sbcorevalid "$1" || return 1
case ${BASH_REMATCH[5]} in alpha) rank=0;; beta) rank=1;; rc) rank=2;; esac
printf '%03d%03d%03d%d%03d' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))" "$((10#${BASH_REMATCH[3]}))" "$rank" "$((10#${BASH_REMATCH[6]:-0}))"
}

upsbcroe(){
local menu upcore compare_target stable preview current_key target_key answer
sbactive
lapre
stable=$(sbcorelatest)
preview=$(sbcorelatest pre)
current_key=$(sbcorekey "$inscore") || current_key=
while true; do
green "当前内核：${inscore:-未知}"
green "1：最新正式版 v$stable（默认）"
green "2：最新测试版 v$preview"
green "3：指定内核版本"
green "4：查看当前与目标版本的区别（不换核）"
green "0：返回上层"
readp "请选择【0-4，回车选正式版】：" menu || return 1
case ${menu:-1} in
0) sb; return;;
1) upcore=$stable;;
2) upcore=$preview;;
3)
green "可指定正式版或测试版，需有可验证的官方 SHA-256。旧版本可能缺少安全修复。"
readp "请输入版本号（如 v1.15.0-beta.6，回车取消）：" upcore || return 1
[[ -n $upcore && $upcore != 0 ]] || continue;;
4)
readp "回车对比正式版，输入 pre 对比测试版，或输入版本号（0 返回）：" compare_target || return 1
case "$compare_target" in
    0) continue;;
    ""|1) compare_target=$stable;;
    pre|2) compare_target=$preview;;
esac
sbcorecompare "$inscore" "${compare_target#[vV]}"
continue;;
*) red "请输入 0 至 4"; continue;;
esac
upcore=${upcore#[vV]}
target_key=$(sbcorekey "$upcore") || { red "版本格式不正确，例如 1.14.11 或 1.15.0-beta.6"; continue; }
green "当前 ${inscore:-未知} → 目标 $upcore"
if [[ ( $inscore == 1.10.* && $upcore != 1.10.* ) || ( $inscore != 1.10.* && $upcore == 1.10.* ) ]]; then
yellow "跨越 1.10 配置边界，换核将切换配置模板。"
fi
if [[ $inscore == *-* && $upcore != *-* ]]; then yellow "将由测试版切换到正式版，测试版专属配置可能不兼容。"; fi
if [[ $current_key == "$target_key" ]]; then
readp "已是该版本，是否重新安装并重启服务？[y/N] " answer || return 1
[[ $answer =~ ^([yY]|[yY][eE][sS])$ ]] || continue
elif [[ $current_key > $target_key ]]; then
readp "将降级，可能缺少安全修复或不兼容当前配置，继续？[y/N] " answer || return 1
[[ $answer =~ ^([yY]|[yY][eE][sS])$ ]] || continue
fi
green "开始下载并更新 Sing-box 内核 $upcore ……请稍等"
local bin config oldnh stage=""
bin=$(sbcorefetch "$upcore") || { yellow "当前内核未做任何改动"; sleep 2; continue; }
config=$(sbcoreconfig "$sbnh" "$upcore")
if command -v python3 >/dev/null && grep -q '^def warp_candidate(' /etc/s-box/sbagent.py 2>/dev/null; then
stage=$(mktemp /etc/s-box/.warp-check.XXXXXX.json) || return 1
if ! python3 /etc/s-box/sbagent.py warp-preview "$config" "$upcore" "$stage"; then
rm -f -- "$stage"; rm -rf "${bin%/*/*}"; red "无法生成候选配置，已取消换核"; return 1
fi
if [[ -s $stage ]]; then config=$stage; else rm -f -- "$stage"; stage=""; fi
fi
# 新内核不兼容当前配置时不替换（原先直接替换，sing-box 无法启动）
if ! (cd /root 2>/dev/null; "$bin" check -c "$config") >/dev/null 2>&1; then
[[ -z $stage ]] || rm -f -- "$stage"
rm -rf "${bin%/*/*}"
red "Sing-box $upcore 与当前配置不兼容（sing-box check 失败），当前内核未做任何改动" && sleep 2; continue
fi
oldnh=$sbnh
cp -f /etc/s-box/sb.json /etc/s-box/sb.json.bak || { [[ -z $stage ]] || rm -f -- "$stage"; red "配置备份失败，已取消换核"; return 1; }
sbcoreinstall "$bin" || { [[ -z $stage ]] || rm -f -- "$stage"; red "替换内核失败，当前内核未做任何改动" ; continue; }
sbnh=$(/etc/s-box/sing-box version 2>/dev/null | awk '/version/{print $NF}' 2>/dev/null | cut -d '.' -f 1,2)
sbgeodb fg
if [[ $config != /etc/s-box/sb.json ]] && ! cp "$config" /etc/s-box/sb.json; then
[[ -z $stage ]] || rm -f -- "$stage"
mv -f /etc/s-box/sing-box.bak /etc/s-box/sing-box
mv -f /etc/s-box/sb.json.bak /etc/s-box/sb.json
sbnh=$oldnh
red "配置迁移失败，已取消换核"
return 1
fi
[[ -z $stage ]] || rm -f -- "$stage"
restartsb
# 新内核启动失败：恢复旧内核与配置。需连续5秒都在运行（启动后立即崩溃时，systemd 会短暂显示 active 后进入自动重启）
local i ok=1
for i in 1 2 3 4 5; do sleep 1; if command -v apk >/dev/null 2>&1; then rc-service sing-box status 2>/dev/null | grep -qw started || ok=; else systemctl is-active sing-box 2>/dev/null | grep -qx active || ok=; fi; done
if [[ -z $ok && -f /etc/s-box/sing-box.bak ]]; then
mv -f /etc/s-box/sing-box.bak /etc/s-box/sing-box
[[ -f /etc/s-box/sb.json.bak ]] && mv -f /etc/s-box/sb.json.bak /etc/s-box/sb.json
sbnh=$oldnh
restartsb
red "Sing-box $upcore 启动失败，已恢复为原内核 $(/etc/s-box/sing-box version 2>/dev/null | awk '/version/{print $NF}')" && sbdiag && sleep 3 && sb
return 1
fi
rm -f /etc/s-box/sb.json.bak
sbshare > /dev/null 2>&1
blue "成功升级/切换 Sing-box 内核版本：$(/etc/s-box/sing-box version | awk '/version/{print $NF}')（原内核保留为 /etc/s-box/sing-box.bak）" && sleep 3 && sb
return
done
}

unins(){
if command -v apk >/dev/null 2>&1; then
for svc in sing-box argo sbagent; do
rc-service "$svc" stop >/dev/null 2>&1
rc-update del "$svc" default >/dev/null 2>&1
done
rm -rf /etc/init.d/{sing-box,argo,sbagent}
else
for svc in sing-box argo sbagent; do
systemctl stop "$svc" >/dev/null 2>&1
systemctl disable "$svc" >/dev/null 2>&1
done
rm -rf /etc/systemd/system/{sing-box.service,argo.service,sbagent.service}
fi
sbhops=$(sed 's://.*::g' /etc/s-box/sb.json 2>/dev/null | jq -r '.inbounds[2].listen_port, .inbounds[3].listen_port' 2>/dev/null | grep -E '^[0-9]+$')
ps -ef | grep "[l]ocalhost:$(sed 's://.*::g' /etc/s-box/sb.json 2>/dev/null | jq -r '.inbounds[1].listen_port')" | awk '{print $2}' | xargs kill 2>/dev/null
ps -ef | grep '[s]bwpph' | awk '{print $2}' | xargs kill 2>/dev/null
kill -15 $(pgrep -f 'websbox' 2>/dev/null) >/dev/null 2>&1
rm -rf /etc/s-box sbyg_update $SBDEPS /usr/bin/sb /root/geoip.db /root/geosite.db /root/warpapi /root/warpip /root/websbox
rm -f /etc/local.d/alpineargo.start /etc/local.d/alpinesub.start /etc/local.d/alpinews5.start
uncronsb
# 只删除指向 Hy2/Tuic 端口的端口跳跃规则（原先清空整个 nat PREROUTING 链，会删掉 Docker 等其它程序的规则）
sbunhop "$sbhops"
sbdns_restore
netfilter-persistent save >/dev/null 2>&1
service iptables save >/dev/null 2>&1
green "Sing-box卸载完成！"
blue "欢迎继续使用Sing-box-yg脚本：bash <(curl -Ls ${sbrepo}/sb.sh)"
echo
}

sblog(){
red "退出日志 Ctrl+c"
if [[ -f /etc/s-box/sing-box.log ]] && grep -q '"output"' /etc/s-box/sb.json 2>/dev/null; then
tail -n 100 -f /etc/s-box/sing-box.log
elif command -v apk >/dev/null 2>&1; then
yellow "暂不支持alpine查看日志"
else
#systemctl status sing-box
journalctl -u sing-box.service -o cat -f
fi
}

sbactive(){
if [[ ! -f /etc/s-box/sb.json ]]; then
red "未正常启动Sing-box，请卸载重装或者选择10查看运行日志反馈" && exit
fi
}

sbshare(){
local sb_share_config
sb_share_config=$(sb_share_json) || { red "无法解析 sb.json，已有分享链接已保留"; return 1; }
gitlabsafe
rm -rf /etc/s-box/{jhdy,vl_reality,vm_ws_argols,vm_ws_argogd,vm_ws,vm_ws_tls,hy2,tuic5,an}.txt
result_vl_vm_hy_tu && resvless && resvmess && reshy2 && restu5
if [[ "$sbnh" != "1.10" ]]; then
resan
fi
cat /etc/s-box/vl_reality.txt 2>/dev/null >> /etc/s-box/jhdy.txt
cat /etc/s-box/vm_ws_argols.txt 2>/dev/null >> /etc/s-box/jhdy.txt
cat /etc/s-box/vm_ws_argogd.txt 2>/dev/null >> /etc/s-box/jhdy.txt
cat /etc/s-box/vm_ws.txt 2>/dev/null >> /etc/s-box/jhdy.txt
cat /etc/s-box/vm_ws_tls.txt 2>/dev/null >> /etc/s-box/jhdy.txt
cat /etc/s-box/hy2.txt 2>/dev/null >> /etc/s-box/jhdy.txt
cat /etc/s-box/tuic5.txt 2>/dev/null >> /etc/s-box/jhdy.txt
cat /etc/s-box/an.txt 2>/dev/null >> /etc/s-box/jhdy.txt
v2sub=$(cat /etc/s-box/jhdy.txt 2>/dev/null)
echo "$v2sub" > /etc/s-box/jhsub.txt
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "🚀【 聚合节点 】节点信息如下：" && sbsleep 2
echo
echo "分享链接"
echo -e "${yellow}$v2sub${plain}"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
sb_client
}

clash_sb_share(){
sbactive
echo
yellow "1：刷新并查看各协议分享链接、二维码、聚合节点"
yellow "2：刷新并查看Mihomo、Sing-box客户端SFA/SFI/SFW三合一配置、Gitlab私有订阅链接"
yellow "3：推送最新节点配置信息(选项1+选项2)到Telegram通知"
yellow "0：返回上层"
readp "请选择【0-3】：" menu
if [ "$menu" = "1" ]; then
sbshare
elif  [ "$menu" = "2" ]; then
green "请稍等……"
sbshare > /dev/null 2>&1
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "Gitlab订阅链接如下："
gitlabsubgo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "🚀Mihomo配置文件显示如下："
red "文件目录 /etc/s-box/clmi.yaml ，复制自建以yaml文件格式为准" && sleep 2
echo
cat /etc/s-box/clmi.yaml
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
red "🚀SFA/SFI/SFW配置文件显示如下："
red "安卓SFA、苹果SFI，win电脑官方文件包SFW请到甬哥Github项目自行下载，"
red "文件目录 /etc/s-box/sbox.json ，复制自建以json文件格式为准" && sleep 2
echo
cat /etc/s-box/sbox.json
echo
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
elif [ "$menu" = "3" ]; then
tgnotice
else
sb
fi
}

acme(){
yellow "证书一键申请已暂停。请使用发行版提供的证书工具，在 /root/ygkkkca 中安装 cert.crt 和 private.key。"
}
cfwarp(){
yellow "第三方 WARP 系统安装脚本已暂停。WARP WireGuard 出站配置仍可在主菜单 3 中管理。"
}
bbr(){
if [[ $vi =~ lxc|openvz ]]; then
yellow "当前 VPS 类型 $vi 不能从容器内设置宿主机 BBR"
return 1
fi
modprobe tcp_bbr >/dev/null 2>&1 || true
if ! sysctl -n net.ipv4.tcp_available_congestion_control | grep -qw bbr; then
red "当前系统内核不支持 BBR，请通过发行版更新内核"
return 1
fi
local config=/etc/sysctl.d/99-sbyg-bbr.conf tmp
mkdir -p /etc/sysctl.d || return 1
tmp=$(mktemp /etc/sysctl.d/.sbyg-bbr.XXXXXX) || return 1
if ! printf 'net.ipv4.tcp_congestion_control = bbr\n' > "$tmp" ||
    ! sysctl -p "$tmp" || ! mv -f -- "$tmp" "$config"; then
rm -f -- "$tmp"
red "应用 BBR 设置失败"
return 1
fi
green "已启用系统内核自带的 BBR"
}

showprotocol(){
allports
sbymfl
tls=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].tls.enabled')
if [[ "$tls" = "false" ]]; then
if ps -ef 2>/dev/null | grep -q '[c]loudflared.*run' || ps -ef 2>/dev/null | grep "[l]ocalhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port')" >/dev/null 2>&1; then
vm_zs="TLS关闭"
argoym="已开启"
else
vm_zs="TLS关闭"
argoym="未开启"
fi
else
vm_zs="TLS开启"
argoym="不支持开启"
fi
hy2_sniname=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[2].tls.key_path')
[[ "$hy2_sniname" = '/etc/s-box/private.key' ]] && hy2_zs="自签证书" || hy2_zs="域名证书"
tu5_sniname=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[3].tls.key_path')
[[ "$tu5_sniname" = '/etc/s-box/private.key' ]] && tu5_zs="自签证书" || tu5_zs="域名证书"
an_sniname=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[4].tls.key_path')
[[ "$an_sniname" = '/etc/s-box/private.key' ]] && an_zs="自签证书" || an_zs="域名证书"
echo -e "Sing-box节点关键信息、已分流域名情况如下："
echo -e "🚀【 Vless-reality 】${yellow}端口:$vl_port  Reality域名证书伪装地址：$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[0].tls.server_name')${plain}"
if [[ "$tls" = "false" ]]; then
echo -e "🚀【   Vmess-ws    】${yellow}端口:$vm_port   证书形式:$vm_zs   Argo状态:$argoym${plain}"
else
echo -e "🚀【 Vmess-ws-tls  】${yellow}端口:$vm_port   证书形式:$vm_zs   Argo状态:$argoym${plain}"
fi
echo -e "🚀【  Hysteria-2   】${yellow}端口:$hy2_port  证书形式:$hy2_zs  转发多端口: $hy2zfport${plain}"
echo -e "🚀【    Tuic-v5    】${yellow}端口:$tu5_port  证书形式:$tu5_zs  转发多端口: $tu5zfport${plain}"
if [[ "$sbnh" != "1.10" ]]; then
echo -e "🚀【    Anytls     】${yellow}端口:$an_port  证书形式:$an_zs${plain}"
fi
if [ -s /etc/s-box/subport.log ]; then
showsubport=$(cat /etc/s-box/subport.log)
if ps -ef 2>/dev/null | grep "$showsubport" | grep -v grep >/dev/null; then
showsubtoken=$(cat /etc/s-box/subtoken.log 2>/dev/null)
subip=$(cat /etc/s-box/server_ip.log 2>/dev/null)
if sbsubtokenok "$showsubtoken" && showsubtoken=$(printf '%s' "$showsubtoken" | jq -sRr @uri) && [[ -n $showsubtoken ]]; then
suburl="$subip:$showsubport/$showsubtoken"
echo "Clash/Mihomo本地IP订阅地址：http://$suburl/clmi.yaml"
echo "Sing-box本地IP订阅地址：http://$suburl/sbox.json"
echo "聚合协议本地IP订阅地址：http://$suburl/jhsub.txt"
fi
fi
fi
if [ "$argoym" = "已开启" ]; then
#echo -e "Vmess-UUID：${yellow}$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[0].users[0].uuid')${plain}"
#echo -e "Vmess-Path：${yellow}$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].transport.path')${plain}"
if ps -ef 2>/dev/null | grep "[l]ocalhost:$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.inbounds[1].listen_port')" >/dev/null 2>&1; then
echo -e "Argo临时域名：${yellow}$(cat /etc/s-box/argo.log 2>/dev/null | grep -a trycloudflare.com | awk 'NR==2{print}' | awk -F// '{print $2}' | awk '{print $1}')${plain}"
fi
if ps -ef 2>/dev/null | grep -q '[c]loudflared.*run'; then
echo -e "Argo固定域名：${yellow}$(cat /etc/s-box/sbargoym.log 2>/dev/null)${plain}"
fi
fi
echo "------------------------------------------------------------------------------------"
if [[ -n $(ps -e | grep sbwpph) ]]; then
s5port=$(cat /etc/s-box/sbwpph.log 2>/dev/null | awk '{print $3}'| awk -F":" '{print $NF}')
s5gj=$(cat /etc/s-box/sbwpph.log 2>/dev/null | awk '{print $6}')
case "$s5gj" in
AT) showgj="奥地利" ;;
AU) showgj="澳大利亚" ;;
BE) showgj="比利时" ;;
BG) showgj="保加利亚" ;;
CA) showgj="加拿大" ;;
CH) showgj="瑞士" ;;
CZ) showgj="捷克" ;;
DE) showgj="德国" ;;
DK) showgj="丹麦" ;;
EE) showgj="爱沙尼亚" ;;
ES) showgj="西班牙" ;;
FI) showgj="芬兰" ;;
FR) showgj="法国" ;;
GB) showgj="英国" ;;
HR) showgj="克罗地亚" ;;
HU) showgj="匈牙利" ;;
IE) showgj="爱尔兰" ;;
IN) showgj="印度" ;;
IT) showgj="意大利" ;;
JP) showgj="日本" ;;
LT) showgj="立陶宛" ;;
LV) showgj="拉脱维亚" ;;
NL) showgj="荷兰" ;;
NO) showgj="挪威" ;;
PL) showgj="波兰" ;;
PT) showgj="葡萄牙" ;;
RO) showgj="罗马尼亚" ;;
RS) showgj="塞尔维亚" ;;
SE) showgj="瑞典" ;;
SG) showgj="新加坡" ;;
SK) showgj="斯洛伐克" ;;
US) showgj="美国" ;;
esac
grep -q "country" /etc/s-box/sbwpph.log 2>/dev/null && s5ms="多地区Psiphon代理模式 (端口:$s5port  国家:$showgj)" || s5ms="本地Warp代理模式 (端口:$s5port)"
echo -e "WARP-plus-Socks5状态：$yellow已启动 $s5ms$plain"
else
echo -e "WARP-plus-Socks5状态：$yellow未启动$plain"
fi
echo "------------------------------------------------------------------------------------"
ww4="warp-wireguard-ipv4优先分流域名：$wfl4"
ww6="warp-wireguard-ipv6优先分流域名：$wfl6"
ws4="warp-socks5-ipv4优先分流域名：$sfl4"
ws6="warp-socks5-ipv6优先分流域名：$sfl6"
l4="VPS本地ipv4优先分流域名：$adfl4"
l6="VPS本地ipv6优先分流域名：$adfl6"
[[ "$sbnh" == "1.10" ]] && ymflzu=("ww4" "ww6" "ws4" "ws6" "l4" "l6") || ymflzu=("ww6" "ws4" "l4" "l6")
for ymfl in "${ymflzu[@]}"; do
if [[ ${!ymfl} != *"未"* ]]; then
echo -e "${!ymfl}"
fi
done
if [[ $ww4 = *"未"* && $ww6 = *"未"* && $ws4 = *"未"* && $ws6 = *"未"* && $l4 = *"未"* && $l6 = *"未"* ]] ; then
echo -e "未设置域名分流"
fi
}

inssbwpph(){
local choice cron
 yellow "附带内核含已知漏洞，已停用 WARP-plus/Psiphon 的新安装和重新启用。"
 yellow "1：停止原有 WARP-plus-Socks5 并取消开机启动"
 yellow "0：返回上层"
 readp "请选择【0-1】：" choice
 [[ $choice == 1 ]] || return 0
 if command -v crontab >/dev/null 2>&1; then
    cron=$(crontab -l 2>/dev/null) && {
        printf '%s\n' "$cron" | sed '\|^@reboot .*nohup $(cat /etc/s-box/sbwpph\.log |d' | crontab - || return 1
    }
 fi
 rm -f -- /etc/local.d/alpinews5.start /etc/s-box/sbwpph.log || return 1
 local exe executable
 for exe in /proc/[0-9]*/exe; do
    executable=$(readlink "$exe" 2>/dev/null) || continue
    if [[ $executable == /etc/s-box/sbwpph || $executable == '/etc/s-box/sbwpph (deleted)' ]]; then
        local pid=\${exe%/exe}
        kill "\${pid##*/}" 2>/dev/null || true
    fi
 done
 green "已执行旧版 WARP-plus-Socks5 的停止操作，并清理开机启动项。"
}

sbagentchk(){
if ! command -v python3 >/dev/null 2>&1; then
green "安装python3依赖……"
if command -v apk >/dev/null 2>&1; then
apk add python3
elif [ -x "$(command -v apt-get)" ]; then
apt-get install -y python3
elif [ -x "$(command -v yum)" ]; then
yum install -y python3
elif [ -x "$(command -v dnf)" ]; then
dnf install -y python3
fi
fi
if ! command -v python3 >/dev/null 2>&1; then
red "python3安装失败，无法使用该功能" && return 1
fi
if [[ ! -s /etc/s-box/sbagent.py ]]; then
sbupdate_agent "${sbrepo}/sbagent.py" /etc/s-box/sbagent.py || { red "API代理下载或校验失败，原文件已保留"; return 1; }
fi
if [[ ! -s /etc/s-box/sbagent.py ]]; then
red "sbagent.py下载失败，请检查VPS能否访问Github" && return 1
fi
sbag="env PYTHONIOENCODING=utf-8 python3 /etc/s-box/sbagent.py"
chmod 700 /etc/s-box 2>/dev/null
}

sbpause(){
echo
readp "按回车键返回……" pausekey
}

sbaccesslog(){
sbactive
sbagentchk || return
if $sbag logstatus 2>/dev/null | grep -q '"enabled": true'; then
logst="${green}已开启${plain}"
else
logst="${red}未开启${plain}"
fi
echo
green "连接访问日志：记录每个连接的源IP、协议、访问目标(含嗅探域名)、出站通道，以及认证失败/主动探测"
echo -e "当前状态：$logst  日志文件：/etc/s-box/sing-box.log (超过10MB自动轮转)"
yellow "注意：Vmess经Argo/CDN转发时，源IP显示为127.0.0.1或CDN节点IP"
echo
yellow "1：开启连接日志记录"
yellow "2：关闭连接日志记录"
yellow "3：查看最近访问记录 (时间/协议/源IP/访问目标/出站)"
yellow "4：按源IP统计 (连接数、失败次数、常访问目标)"
yellow "5：按访问目标统计 (访问次数、来源IP数)"
yellow "6：查询指定源IP或访问目标的记录"
yellow "7：查看认证失败/主动探测记录"
yellow "8：查看当前在线客户端IP"
yellow "9：实时查看原始日志"
yellow "10：清空日志"
yellow "11：流量统计查询 (按IP/访问地址/日期/小时/协议，可选时间段)"
yellow "12：开启/关闭流量统计"
yellow "13：日志策略 (单文件上限/归档份数/压缩/保留天数)"
yellow "14：按时间段删除日志"
yellow "15：清理流量统计记录"
yellow "0：返回主菜单"
readp "请选择【0-15】：" menu
case "$menu" in
1 ) $sbag logon >/dev/null && green "连接日志已开启";;
2 ) $sbag logoff >/dev/null && green "连接日志已关闭";;
3 ) readp "显示最近几条记录 (回车默认50)：" num
$sbag logs --limit "${num:-50}";;
4 ) readp "统计最近几小时 (回车默认24)：" hours
$sbag stats --by ip --hours "${hours:-24}";;
5 ) readp "统计最近几小时 (回车默认24)：" hours
$sbag stats --by dest --hours "${hours:-24}";;
6 ) readp "输入源IP (可部分匹配，回车跳过)：" qip
readp "输入访问目标关键字 (如 google，回车跳过)：" qkw
$sbag logs --limit 300 ${qip:+--ip "$qip"} ${qkw:+--q "$qkw"};;
7 ) $sbag logs --err --limit 100;;
8 ) $sbag peers;;
9 ) red "退出 Ctrl+c" && tail -n 50 -f /etc/s-box/sing-box.log;;
10 ) $sbag clearlog >/dev/null && green "日志已清空";;
11 ) yellow "统计方式：1、按源IP (回车默认)  2、按访问地址  3、按日期  4、按小时  5、按协议  6、按 源IP+访问地址"
readp "请选择【1-6】：" sel
case "$sel" in 2 ) by=host;; 3 ) by=day;; 4 ) by=hour;; 5 ) by=inbound;; 6 ) by=ip_host;; * ) by=ip;; esac
readp "开始时间 (如 2026-11-01 或 2026-11-01 08:00，回车表示最近24小时)：" tstart
readp "结束时间 (回车表示现在)：" tend
readp "筛选源IP (可部分匹配，回车跳过)：" qip
readp "筛选访问地址关键字 (回车跳过)：" qkw
$sbag traffic --by "$by" ${tstart:+--start "$tstart"} ${tend:+--end "$tend"} ${qip:+--ip "$qip"} ${qkw:+--host "$qkw"} --limit 50;;
12 ) yellow "1：开启流量统计  2：关闭流量统计"
readp "请选择【1-2】：" sel
if [ "$sel" = "1" ]; then
$sbag trafficon >/dev/null && green "流量统计已开启 (需API服务运行，主菜单19)"
systemctl is-active sbagent >/dev/null 2>&1 || rc-service sbagent status 2>/dev/null | grep -q started || yellow "API服务未运行，流量不会被采集，请在主菜单19安装/启动"
elif [ "$sel" = "2" ]; then
$sbag trafficoff >/dev/null && green "流量统计已关闭"
fi;;
13 ) $sbag logpolicy
readp "单个日志文件上限MB (回车不修改)：" mb
readp "保留归档份数 (回车不修改)：" keep
readp "归档是否gzip压缩 1、是 0、否 (回车不修改)：" gz
readp "归档保留天数，0为不限 (回车不修改)：" days
$sbag logpolicy ${mb:+--max-mb "$mb"} ${keep:+--keep "$keep"} ${gz:+--compress "$gz"} ${days:+--retain-days "$days"};;
14 ) yellow "1：删除N天以前的日志  2：删除指定时间段的日志"
readp "请选择【1-2】：" sel
if [ "$sel" = "1" ]; then
readp "删除几天以前的日志：" days
[ -n "$days" ] && $sbag logprune --days "$days"
elif [ "$sel" = "2" ]; then
readp "开始时间 (如 2026-11-01 08:00)：" tstart
readp "结束时间 (如 2026-11-02)：" tend
$sbag logprune --start "$tstart" --end "$tend"
fi;;
15 ) readp "删除几天以前的流量记录 (回车默认90)：" days
$sbag trafficpurge --days "${days:-90}";;
* ) sb;;
esac
sbpause && sbaccesslog
}

sbresetgo(){
yellow "重置后旧的节点链接与订阅链接立即失效，所有客户端需要重新导入新节点"
readp "确认重置？(y/N)：" yn
if [[ "$yn" != "y" && "$yn" != "Y" ]]; then
return
fi
green "正在重置参数并重启Sing-box，请稍等……"
if $sbag reset "$1"; then
echo
green "参数重置完成，最新节点与订阅链接如下 (已自动同步本地订阅/Gitlab订阅/TG推送)："
echo
$sbag links --plain
else
red "重置失败，配置已自动回滚"
fi
}

sbresetmenu(){
sbactive
sbagentchk || return
echo
green "防泄露参数重置：节点或订阅链接泄露后，一键更换参数使旧链接全部失效"
lastreset=$(tail -n 1 /etc/s-box/sbreset.log 2>/dev/null)
[[ -n $lastreset ]] && blue "上次重置：$lastreset"
schedcron=$($sbag schedule | grep -o '"cron": "[^"]*"' | cut -d'"' -f4)
blue "定时重置：${schedcron:-未设置}"
echo
yellow "1：一键重置【UUID(密码)+Vmess路径+Reality密钥+订阅路径】(推荐)"
yellow "2：一键重置全部【选项1 + Vless/Hy2/Tuic/Anytls端口】"
yellow "3：仅重置UUID(密码)与Vmess路径"
yellow "4：仅重置Reality密钥对与short_id"
yellow "5：仅重置Vless/Hy2/Tuic/Anytls端口 (Vmess端口不变，端口跳跃自动跟随)"
yellow "6：仅重置本地IP订阅链接路径"
yellow "7：设置定时自动重置"
yellow "8：设置泄露检测 (一段时间内源IP数量超过阈值时，TG通知或自动重置)"
yellow "0：返回主菜单"
readp "请选择【0-8】：" menu
case "$menu" in
1 ) sbresetgo all;;
2 ) red "注意：请确保VPS后台防火墙已开放全部端口" && sbresetgo full;;
3 ) sbresetgo uuid,path;;
4 ) sbresetgo reality;;
5 ) red "注意：请确保VPS后台防火墙已开放全部端口" && sbresetgo ports;;
6 ) sbresetgo subtoken;;
7 ) yellow "1：每天04:00自动重置 (选项1的项目)"
yellow "2：每周一04:00自动重置 (选项1的项目)"
yellow "3：关闭定时重置"
readp "请选择【1-3】：" sel
case "$sel" in
1 ) $sbag schedule daily all >/dev/null && green "已设置每天04:00自动重置";;
2 ) $sbag schedule weekly all >/dev/null && green "已设置每周一04:00自动重置";;
3 ) $sbag schedule off >/dev/null && green "已关闭定时重置";;
esac
yellow "提示：设置TG推送(主菜单3-5)后，重置后的新节点会自动推送到TG";;
8 ) $sbag leakconf
yellow "1：开启泄露检测"
yellow "2：关闭泄露检测"
yellow "3：立即检测一次"
readp "请选择【1-3】：" sel
if [ "$sel" = "1" ]; then
readp "统计最近几小时内的源IP (回车默认24)：" hours
readp "不同源IP数量超过多少视为泄露 (回车默认10)：" thr
readp "超过阈值时：1、仅TG通知 (回车默认)  2、自动重置参数并TG推送新节点：" act
[ "$act" = "2" ] && act=reset || act=notify
$sbag leakconf --enabled 1 --hours "${hours:-24}" --threshold "${thr:-10}" --action "$act" --items all >/dev/null && green "泄露检测已开启，每小时检测一次"
$sbag logstatus | grep -q '"enabled": true' || yellow "连接日志未开启，请在主菜单17开启，否则无法检测"
elif [ "$sel" = "2" ]; then
$sbag leakconf --enabled 0 >/dev/null && green "泄露检测已关闭"
elif [ "$sel" = "3" ]; then
$sbag leakcheck
fi;;
* ) sb;;
esac
sbpause && sbresetmenu
}

sbapiask(){
sbapi_on=
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green "零、是否开启API管理？"
blue "配合 sing-box-yg-worker (Cloudflare Worker) 网页面板，统一管理多台服务器：访问日志、流量统计、一键重置参数、订阅等"
yellow "1：开启"
yellow "2：暂不开启 (回车默认，以后可在主菜单19开启)"
readp "请选择【1-2】：" menu
[ "$menu" = "1" ] || return 0
port=
readp "\n设置API端口 (TCP，回车跳过为10000-65535之间的随机端口)：" port
chooseport
apiport=$port
echo
green "设置API权限 (Token万一泄露时，限制对方能做的事)："
yellow "1：完全管理：查看日志/流量、查看节点链接、重置参数、重启等 (回车默认)"
yellow "2：只读 + 查看节点链接：不能重置、重启或修改任何设置"
yellow "3：仅只读：只能查看状态、日志与流量，看不到节点链接"
readp "请选择【1-3】：" sel
case "$sel" in
2 ) apiperms=read,links;;
3 ) apiperms=read;;
* ) apiperms=read,links,manage;;
esac
yellow "是否允许在面板中远程升级本脚本与 sing-box 内核？(会从 GitHub 下载并运行新版本，仅「完全管理」时可用)"
readp "1、不允许 (回车默认，更安全)  2、允许：" sel
[[ "$sel" = "2" && "$apiperms" = "read,links,manage" ]] && apiperms=read,links,manage,upgrade
echo
yellow "可选：只允许指定IP/网段访问API，多个用逗号分隔 (回车不限制)"
yellow "注意：Cloudflare Worker 的出口IP不固定，填写后Worker面板可能无法连接，一般请直接回车"
readp "API访问IP白名单：" apiallow
readp "是否开启流量统计 (按日期/IP/访问地址统计流量)？1、开启 (回车默认)  2、不开启：" apitraffic
sbapi_on=1
green "API设置已记录，将在Sing-box安装完成后启用"
}

sbapido(){
[[ -n $sbapi_on ]] || return 0
sbagentchk || return 0
# 询问时协议端口尚未确定：若与协议端口冲突则自动换一个
if [[ " $port_vl_re $port_vm_ws $port_hy2 $port_tu $port_an " == *" $apiport "* ]] || sbportbusy "$apiport"; then
apiport=$(shuf -i 10000-65535 -n 1)
while sbportbusy "$apiport"; do apiport=$(shuf -i 10000-65535 -n 1); done
yellow "API端口与协议端口冲突，已改为：$apiport"
fi
if ! $sbag apiinstall --port "$apiport" --perms "$apiperms" --allow "$apiallow" >/dev/null; then
red "API服务安装失败，可稍后在主菜单19重试" && return 0
fi
if [ "$apitraffic" != "2" ]; then
$sbag trafficon >/dev/null 2>&1 || yellow "流量统计开启失败，可稍后在主菜单17重试"
fi
}

sbapimenu(){
sbactive
sbagentchk || return
echo
green "API管理：配合 sing-box-yg-worker (Cloudflare Worker) 网页面板，统一管理多台服务器"
green "通信使用 AES-256 + HMAC 签名加密，带防重放校验；未授权请求一律返回404"
if [[ -f /etc/s-box/sbapi.json ]]; then
if command -v apk >/dev/null 2>&1; then
rc-service sbagent status 2>/dev/null | grep -q started && apist="${green}运行中${plain}" || apist="${red}未运行${plain}"
else
systemctl is-active sbagent >/dev/null 2>&1 && apist="${green}运行中${plain}" || apist="${red}未运行${plain}"
fi
else
apist="${yellow}未安装${plain}"
fi
echo -e "API服务状态：$apist"
echo
yellow "1：安装/重启API服务 (随机端口与密钥)"
yellow "2：查看对接信息 (复制到Worker面板的「添加服务器」)"
yellow "3：更换API密钥Token"
yellow "4：更换API端口"
yellow "5：卸载API服务"
yellow "6：设置API权限 (完全管理 / 只读+节点链接 / 仅只读)"
yellow "7：设置API访问IP白名单"
yellow "8：设置两次重置参数的最小间隔 (防止Token泄露后被反复重置)"
yellow "9：查看API访问审计日志 (来源IP、操作、结果)"
yellow "10：API本机接入自检（可复制脱敏摘要）"
yellow "0：返回主菜单"
readp "请选择【0-10】：" menu
case "$menu" in
1 ) $sbag apiinstall >/dev/null && green "API服务已启动" && sbapishow && sbfwask "tcp/$(sbapiport)";;
2 ) sbapishow;;
3 ) $sbag apiinstall --regen >/dev/null && green "API密钥已更换，请同步更新Worker面板中的服务器配置" && sbapishow;;
4 ) readp "输入新的API端口 [TCP] (回车随机)：" port
chooseport
apiport=$port
$sbag apiinstall --port "$apiport" >/dev/null && green "API端口已更换" && sbapishow && sbfwask "tcp/$apiport";;
5 ) $sbag apiuninstall >/dev/null && green "API服务已卸载";;
6 ) yellow "1：完全管理  2：只读 + 查看节点链接  3：仅只读  4：完全管理 + 允许面板远程升级脚本与 sing-box 内核"
yellow "说明：只有选项4允许通过API安装新代码（只从本仓库与 SagerNet 官方发布下载，面板不能指定地址），其余权限都无法在VPS上执行任何命令"
readp "请选择【1-4】：" sel
case "$sel" in
1 ) $sbag apiset --perms read,links,manage >/dev/null && green "已设置为完全管理";;
4 ) $sbag apiset --perms read,links,manage,upgrade >/dev/null && green "已设置为完全管理 + 允许远程升级";;
2 ) $sbag apiset --perms read,links >/dev/null && green "已设置为只读 + 查看节点链接";;
3 ) $sbag apiset --perms read >/dev/null && green "已设置为仅只读";;
esac;;
7 ) blue "当前白名单：$(python3 -c 'import json;print(",".join(json.load(open("/etc/s-box/sbapi.json")).get("allow") or []) or "不限制")' 2>/dev/null)"
yellow "注意：Cloudflare Worker 的出口IP不固定，填写后Worker面板可能无法连接"
readp "输入IP/网段，多个用逗号分隔 (输入 0 表示取消限制，回车不修改)：" apiallow
if [ "$apiallow" = "0" ]; then
$sbag apiset --allow "" >/dev/null && green "已取消IP限制"
elif [ -n "$apiallow" ]; then
$sbag apiset --allow "$apiallow" >/dev/null && green "IP白名单已更新"
fi;;
8 ) readp "两次重置的最小间隔秒数 (回车默认600，0表示不限制)：" sec
$sbag apiset --reset-interval "${sec:-600}" >/dev/null && green "已设置";;
9 ) $sbag apilog --lines 100;;
10 ) $sbag apidiagnose;;
* ) sb;;
esac
sbpause && sbapimenu
}

sbapiport(){ python3 -c 'import json;print(json.load(open("/etc/s-box/sbapi.json"))["port"])' 2>/dev/null; }
sbapishow(){
if [[ ! -f /etc/s-box/sbapi.json ]]; then
yellow "API服务未安装" && return
fi
echo
green "对接信息如下 (整段JSON粘贴到Worker面板「添加服务器」即可)："
blue "$($sbag apiinfo | python3 -c 'import json,sys;d=json.load(sys.stdin);print(json.dumps({k:d[k] for k in ("name","host","port","path","token")},ensure_ascii=False))')"
blue "API权限：$($sbag apiinfo | python3 -c 'import json,sys;m={"read":"只读","links":"节点链接","manage":"管理","upgrade":"远程升级"};print("、".join(m.get(x,x) for x in json.load(sys.stdin)["perms"]))')"
echo
yellow "1、请确保VPS防火墙/安全组已开放该TCP端口：$(sbapiport)"
yellow "2、Token等同于服务器管理权限，切勿泄露；如已泄露请选择3更换"
yellow "3、如果本机IP为IPV6，Worker也可直接连接"
}

sbsm(){
echo
green "关注甬哥YouTube频道：https://youtube.com/@ygkkk?sub_confirmation=1 了解最新代理协议与翻墙动态"
echo
blue "sing-box-yg脚本视频教程：https://www.youtube.com/playlist?list=PLMgly2AulGG_Affv6skQXWnVqw7XWiPwJ"
echo
blue "sing-box-yg脚本博客说明：http://ygkkk.blogspot.com/2023/10/sing-box-yg.html"
echo
blue "sing-box-yg脚本项目地址：https://github.com/yonggekkk/sing-box-yg"
echo
blue "推荐甬哥新品：ArgoSBX一键无交互小钢炮脚本"
blue "ArgoSBX项目地址：https://github.com/yonggekkk/argosbx"
echo
}

# 有IPv4的VPS上 resolv.conf 只剩 NAT64 DNS（旧版本误判纯IPv6的后果，所有域名无法解析）→ 自动恢复
sbdns_isnat64 && sbnet4 && sbdns_restore

# 非交互入口：sbagent 重置参数后调用，重新生成分享链接/订阅并推送 Gitlab、TG
if [[ "$1" == "--share" ]]; then
sbactive
sbshare > /dev/null 2>&1 || exit 1
[[ -d /etc/s-box/.git ]] && gitlabsubgo > /dev/null 2>&1
[[ -f /etc/s-box/sbtg.sh ]] && bash /etc/s-box/sbtg.sh > /dev/null 2>&1
exit 0
fi

# 主菜单需要的网络查询同时在后台进行，避免依次等待
sbpre=$(mktemp -d 2>/dev/null) || { echo "无法创建菜单临时目录" >&2; exit 1; }
curl -q --proto-redir '=https' -sL --max-time 5 ${sbrepo}/version > "$sbpre/ver" 2>/dev/null & sbpp1=$!
curl -Ls --max-time 3 https://data.jsdelivr.com/v1/package/gh/SagerNet/sing-box > "$sbpre/jsd" 2>/dev/null & sbpp2=$!
v4v6_start
clear
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~" 
echo -e "${bblue} ░██     ░██      ░██ ██ ██         ░█${plain}█   ░██     ░██   ░██     ░█${red}█   ░██${plain}  "
echo -e "${bblue}  ░██   ░██      ░██    ░░██${plain}        ░██  ░██      ░██  ░██${red}      ░██  ░██${plain}   "
echo -e "${bblue}   ░██ ░██      ░██ ${plain}                ░██ ██        ░██ █${red}█        ░██ ██  ${plain}   "
echo -e "${bblue}     ░██        ░${plain}██    ░██ ██       ░██ ██        ░█${red}█ ██        ░██ ██  ${plain}  "
echo -e "${bblue}     ░██ ${plain}        ░██    ░░██        ░██ ░██       ░${red}██ ░██       ░██ ░██ ${plain}  "
echo -e "${bblue}     ░█${plain}█          ░██ ██ ██         ░██  ░░${red}██     ░██  ░░██     ░██  ░░██ ${plain}  "
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~" 
white "甬哥Github项目  ：github.com/yonggekkk"
white "甬哥Blogger博客 ：ygkkk.blogspot.com"
white "甬哥YouTube频道 ：www.youtube.com/@ygkkk"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~" 
white "Vless-reality-vision、Vmess-ws(tls)+Argo、Hy2、Tuic、Anytls 五协议共存脚本"
white "脚本快捷方式：sb"
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green " 1. 一键安装 Sing-box" 
green " 2. 删除卸载 Sing-box"
white "----------------------------------------------------------------------------------"
green " 3. 变更配置 【双证书TLS/UUID路径/Argo/IP优先/TG通知/Warp/订阅/CDN优选】" 
green " 4. 更改主端口/添加多端口跳跃复用" 
green " 5. 三通道域名分流"
green " 6. 关闭/重启 Sing-box"   
green " 7. 更新 Sing-box-yg 脚本"
green " 8. 更新/切换/指定 Sing-box 内核版本"
white "----------------------------------------------------------------------------------"
green " 9. 刷新并查看节点 【Mihomo/SFA+SFI+SFW三合一配置/订阅链接/推送TG通知】"
green "10. 查看 Sing-box 运行日志"
green "11. 一键原版BBR+FQ加速"
green "12. 管理 Acme 申请域名IP证书"
green "13. 管理 Warp 查看Netflix/ChatGPT解锁情况"
green "14. 添加 WARP-plus-Socks5 代理模式 【本地Warp/多地区Psiphon-VPN】"
green "15. 更换IP刷新本地IP、调整IPV4/IPV6配置输出"
white "----------------------------------------------------------------------------------"
green "16. Sing-box-yg脚本使用说明书"
green "17. 连接访问日志 【查看源IP/访问链接/统计/探测记录】"
green "18. 防泄露参数重置 【UUID/Reality密钥/端口/订阅路径，定时重置/泄露检测】"
green "19. API管理 【对接Cloudflare Worker网页面板，多服务器统一管理】"
white "----------------------------------------------------------------------------------"
green " 0. 退出脚本"
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
insV=$(cat /etc/s-box/v 2>/dev/null)
insV=${insV%$'\r'}
wait $sbpp1 2>/dev/null
verinfo=$(cat "$sbpre/ver" 2>/dev/null)
latestV=$(printf '%s\n' "$verinfo" | awk 'NR == 1 { sub(/[[:space:]]*更新内容.*$/, ""); sub(/\r$/, ""); print; exit }')
[[ $latestV =~ ^v[0-9]+(\.[0-9]+)+$ ]] || latestV=""
if [ -f /etc/s-box/v ]; then
if [[ -n $latestV && $insV == "$latestV" ]]; then
echo -e "当前 Sing-box-yg 脚本最新版：${bblue}${insV}${plain} (已安装)"
else
echo -e "当前 Sing-box-yg 脚本版本号：${bblue}${insV}${plain}"
if [[ -z $latestV || ! $insV =~ ^v[0-9]+(\.[0-9]+)+$ ]]; then
yellow "暂时无法比较已安装和远端脚本版本"
else
release_notes=$(printf '%s\n' "$verinfo" | sbreleasenotes "$insV")
if [[ -n $release_notes ]]; then
echo -e "检测到最新 Sing-box-yg 脚本版本号：${yellow}${latestV}${plain} (可选择7进行更新)"
printf '%b%s%b\n' "$yellow" "$release_notes" "$plain"
fi
fi
fi
else
echo -e "当前 Sing-box-yg 脚本版本号：${bblue}${latestV}${plain}"
yellow "未安装 Sing-box-yg 脚本！请先选择 1 安装"
fi

wait $sbpp2 2>/dev/null
lapre "$sbpre/jsd"
rm -rf "$sbpre"
sbpre=
if [ -f '/etc/s-box/sb.json' ]; then
if [[ $inscore =~ ^[0-9.]+$ ]]; then
if [ "${inscore}" = "${latcore}" ]; then
echo
echo -e "当前 Sing-box 最新正式版内核：${bblue}${inscore}${plain} (已安装)"
echo
echo -e "当前 Sing-box 最新测试版内核：${bblue}${precore}${plain} (可切换)"
else
echo
echo -e "当前 Sing-box 已安装正式版内核：${bblue}${inscore}${plain}"
echo -e "检测到最新 Sing-box 正式版内核：${yellow}${latcore}${plain} (可选择8进行更新)"
echo
echo -e "当前 Sing-box 最新测试版内核：${bblue}${precore}${plain} (可切换)"
fi
else
if [ "${inscore}" = "${precore}" ]; then
echo
echo -e "当前 Sing-box 最新测试版内核：${bblue}${inscore}${plain} (已安装)"
echo
echo -e "当前 Sing-box 最新正式版内核：${bblue}${latcore}${plain} (可切换)"
else
echo
echo -e "当前 Sing-box 已安装测试版内核：${bblue}${inscore}${plain}"
echo -e "检测到最新 Sing-box 测试版内核：${yellow}${precore}${plain} (可选择8进行更新)"
echo
echo -e "当前 Sing-box 最新正式版内核：${bblue}${latcore}${plain} (可切换)"
fi
fi
else
echo
echo -e "当前 Sing-box 最新正式版内核：${bblue}${latcore}${plain}"
echo -e "当前 Sing-box 最新测试版内核：${bblue}${precore}${plain}"
fi
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo -e "VPS状态如下："
echo -e "系统:$blue$op$plain  \c";echo -e "内核:$blue$version$plain  \c";echo -e "处理器:$blue$cpu$plain  \c";echo -e "虚拟化:$blue$vi$plain  \c";echo -e "BBR算法:$blue$bbr$plain"
v4v6_collect
if [[ "$v6" == "2a09"* ]]; then
w6="【WARP】"
fi
if [[ "$v4" == "104.28"* ]]; then
w4="【WARP】"
fi
[[ -z $v4 ]] && showv4='IPV4地址丢失，请切换至IPV6或者重装Sing-box' || showv4=$v4$w4
[[ -z $v6 ]] && showv6='IPV6地址丢失，请切换至IPV4或者重装Sing-box' || showv6=$v6$w6
if [[ -z $v4 ]]; then
vps_ipv4='无IPV4'      
vps_ipv6="$v6"
location="$v6dq"
elif [[ -n $v4 &&  -n $v6 ]]; then
vps_ipv4="$v4"    
vps_ipv6="$v6"
location="$v4dq"
else
vps_ipv4="$v4"    
vps_ipv6='无IPV6'
location="$v4dq"
fi
echo -e "本地IPV4地址：$blue$vps_ipv4$w4$plain   本地IPV6地址：$blue$vps_ipv6$w6$plain"
echo -e "服务器地区：$blue$location$plain"
if [[ "$sbnh" == "1.10" ]]; then
rpip=$(sed 's://.*::g' /etc/s-box/sb.json | jq -r '.outbounds[0].domain_strategy') 2>/dev/null
if [[ $rpip = 'prefer_ipv6' ]]; then
v4_6="IPV6优先出站($showv6)"
elif [[ $rpip = 'prefer_ipv4' ]]; then
v4_6="IPV4优先出站($showv4)"
elif [[ $rpip = 'ipv4_only' ]]; then
v4_6="仅IPV4出站($showv4)"
elif [[ $rpip = 'ipv6_only' ]]; then
v4_6="仅IPV6出站($showv6)"
fi
echo -e "代理IP优先级：$blue$v4_6$plain"
fi
if command -v apk >/dev/null 2>&1; then
status_cmd="rc-service sing-box status"
status_pattern="started"
else
status_cmd="systemctl is-active sing-box"
status_pattern="active"
fi
if [[ -n $($status_cmd 2>/dev/null | grep -w "$status_pattern") && -f '/etc/s-box/sb.json' ]]; then
echo -e "Sing-box状态：$blue运行中$plain"
elif [[ -z $($status_cmd 2>/dev/null | grep -w "$status_pattern") && -f '/etc/s-box/sb.json' ]]; then
echo -e "Sing-box状态：$yellow未启动，选择10查看日志并反馈，建议切换正式版内核或卸载重装脚本$plain"
else
echo -e "Sing-box状态：$red未安装$plain"
fi
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
if [ -f '/etc/s-box/sb.json' ]; then
showprotocol
fi
red "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo
readp "请输入数字【0-19】:" Input
case "$Input" in  
 1 ) instsllsingbox;;
 2 ) unins;;
 3 ) changeserv;;
 4 ) changeport;;
 5 ) changefl;;
 6 ) stclre;;
 7 ) upsbyg;; 
 8 ) upsbcroe;;
 9 ) clash_sb_share;;
10 ) sblog;;
11 ) bbr;;
12 ) acme;;
13 ) cfwarp;;
14 ) inssbwpph;;
15 ) wgcfgo && sbshare;;
16 ) sbsm;;
17 ) sbaccesslog;;
18 ) sbresetmenu;;
19 ) sbapimenu;;
 * ) exit 
esac
