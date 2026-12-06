#!/system/bin/sh
# The guest's ConnectivityService cannot install its routes into the host's
# netd: every addRoute fails with "No such file or directory", so the final
# catch-all ip rule keeps pointing at a table from a previous network and all
# traffic ends in the "unreachable" rule. Symptom: the modem reports
# MOBILE[LTE] CONNECTED / VALIDATED, yet every app (Aurora, Play Store) says
# "check your internet connection" and even ping to the gateway fails.
# Keep a private table (4242) in sync with the live interface - wifi first,
# else mobile/CLAT - and point a catch-all rule at it. Idempotent.
# (Since guest_start.sh restarts netd, the guest's routes do reach netd's own
# tables; 0.4.58 limits the rule to what the phone itself sends, iif lo, so the
# hotspot's forwarded traffic keeps netd's tethering rules.)
# Usable = an IPv4 address AND a carrier. After One UI stops, wlan0 keeps One
# UI's DHCP address with the link down (run 28: 192.168.x.y on a "linkdown"
# wlan0 all session); picking it sent all traffic to a dead link.
# 0.5.56: both the host's watcher and the guest's app loop run this every 10 s,
# screen off too, about 40 programs a pass (A35 battery report: the loops' CPU
# plus Samsung's per-program FIVE check in kworkers). Links, addresses, rules
# and routes are summed first; when they are as this script last left them
# there is nothing to repair and it stops there. The sum is written when the
# script ends (after its own changes); the switch removes it at every start.
# ONEOS_NETFIX_FULL=1 always runs it.
NFS="${0%/*}/.net_fix.sum"
# Brief forms and IPv4 routes only: the address lifetimes and IPv6 route
# expiries count down every second (A36: no pass ever matched with them).
nf_sum() { { ip -br link show; ip -4 -br addr show; ip rule show; ip -4 route show table all; } 2>/dev/null | md5sum; }
NFNOW=$(nf_sum)
if [ "${ONEOS_NETFIX_FULL:-0}" != 1 ] && [ -n "$NFNOW" ]; then
    NFOLD=""; [ -f "$NFS" ] && read -r NFOLD < "$NFS"
    [ "$NFOLD" = "$NFNOW" ] && exit 0
fi
trap 'nf_sum > "$NFS" 2>/dev/null' EXIT
usable() {
    [ "$(cat "/sys/class/net/$1/carrier" 2>/dev/null)" = 1 ] &&
        ip -4 addr show "$1" 2>/dev/null | grep -q "inet "
}
# Without Wi-Fi: the mobile interface netd made the default network (its rule
# "fwmark 0x0/0xffff iif lo lookup <if>"), then the first usable rmnet_data.
# The first one alone could be the IMS PDN (0.4.60 reports 5278f632, 4cc84045:
# 4242 on the IMS rmnet_data for a while, the phone's internet into the IMS APN).
# 0.5.57: a rule's table as its interface. The host's ip names netd's tables ("lookup rmnet_data8"), the guest's
# prints their numbers ("lookup 1219", no rt_tables names in its namespace). Both copies of this script (the
# host watcher and the guest's app loop) run on the same rules, and the guest copy found no default-network
# rule, fell back to the first usable rmnet_data (the IMS PDN) and dropped every 14998 rule, which the host
# copy put back: the two undid each other all session, mobile data broken (S25 Ultra PixelOS 6d195291).
tdev() {
    case "$1" in
        ''|*[!0-9]*) echo "$1" ;;
        *) ip route show table "$1" 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}' ;;
    esac
}
iface=""
if usable wlan0; then
    iface=wlan0
else
    d=$(tdev "$(ip rule show 2>/dev/null | awk '/fwmark 0x0\/0xffff iif lo lookup / {print $NF; exit}')")
    case "$d" in rmnet_data*) usable "$d" && iface=$d ;; esac
    [ -n "$iface" ] || for d in $(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | sed 's/@.*//' | grep '^rmnet_data'); do
        if usable "$d"; then iface=$d; break; fi
    done
fi
[ -z "$iface" ] && exit 0
subnet=$(ip route show table all 2>/dev/null | awk -v d="$iface" \
    '$2=="dev" && $3==d && $0 ~ /scope link/ && $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\// {print $1; exit}')
[ -z "$subnet" ] && exit 0
gw=$(ip route show table all 2>/dev/null | awk -v d="$iface" \
    '$1=="default" && $2=="via" && $4=="dev" && $5==d && $3 ~ /^[0-9]+\./ {print $3; exit}')
case "$iface" in
    # Raw-IP link, no ARP: a device route is enough. Carriers hand out small
    # subnets (run 27: a /30), where a guessed ".1" gateway is not even inside.
    rmnet_data*) via="dev $iface" ;;
    # no IPv4 default anywhere (netd never installed one): assume the first host
    *) [ -z "$gw" ] && gw="${subnet%.*}.1"; via="via $gw dev $iface" ;;
esac
cur_if=$(ip route show table 4242 2>/dev/null | awk '$1=="default"{for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); exit}}')
if [ "$cur_if" != "$iface" ]; then
    ip route flush table 4242 2>/dev/null
    echo "net route: table 4242 now uses $iface ($via), was ${cur_if:-none}"
fi
ip route replace "$subnet" dev "$iface" table 4242 2>/dev/null
ip route replace default $via table 4242 2>/dev/null
# The phone's other IPv4 subnets (the hotspot's swlan0, USB and Bluetooth
# tethering, Wi-Fi Direct) are not reached through the upstream: throw them out
# of 4242, so the lookup falls through to netd's own tables as on One UI.
# Without this, every reply the phone itself sends to a hotspot client (DNS
# from dnsmasq, ICMP) took 4242's default back out of the upstream (S25 Ultra
# ColorOS sessions 30124d7e and 516ef4ce: clients connected, no internet).
# Prefixes shorter than /8 are left alone (a VPN's 0.0.0.0/1 split routes).
want=$(ip route show table all 2>/dev/null | awk -v d="$iface" \
    '$2=="dev" && $3!=d && $0 ~ / scope link/ && $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/([89]|[12][0-9]|3[0-2])$/ {print $1}' | sort -u)
have=$(ip route show table 4242 2>/dev/null | awk '$1=="throw"{print $2}')
for p in $have; do
    case " $(echo $want) " in *" $p "*) ;; *) ip route del throw "$p" table 4242 2>/dev/null ;; esac
done
for p in $want; do
    case " $(echo $have) " in
        *" $p "*) ;;
        *) ip route replace throw "$p" table 4242 2>/dev/null && echo "net route: $p stays on netd's routes (not $iface)" ;;
    esac
done
# Priority must beat the per-uid rules netd already installed for previous
# networks (15040/29040/29998): app sockets carry an fwmark, so a catch-all
# placed after those still sends them into a dead table even though root's
# unmarked pings work.
# Only what the phone itself sends (iif lo). Forwarded packets keep netd's
# rules: the tethering module's "iif swlan0 lookup <upstream>" and the route
# back to the client's subnet. "from all lookup 4242" sent every reply from
# the internet to a hotspot client back out of the upstream, where the FORWARD
# chain dropped it.
cur=$(ip rule show 2>/dev/null | awk '/^14999:/{print; exit}')
case "$cur" in
    *"iif lo lookup 4242"*) ;;
    *)
        for n in 1 2 3; do ip rule del priority 14999 2>/dev/null || break; done
        ip rule add iif lo lookup 4242 priority 14999 2>/dev/null
        ip rule del priority 31999 2>/dev/null
        echo "net route repaired: $iface $subnet gw $gw"
        ;;
esac
# Sockets bound to a mobile network on purpose (Samsung IMS's SIP to the
# P-CSCF, MMS) carry that network's netId in their fwmark; netd routes them
# with its explicit-network rules (priority 16000, "fwmark 0x1<netId>/0x1ffff
# iif lo lookup rmnet_dataN"), which come after 14999. 0.4.60 S918B Viettel
# (65e30c5c): every REGISTER to 10.204.64.81 left through table 4242's
# rmnet_data0 and ended in TimerF; the one REGISTER sent while 4242 happened to
# use the IMS interface got its 401 at once. The same rules again at 14998, so
# they win over 4242; a table without a matching route falls through to 14999
# as before. Only mobile interfaces; kept in step with netd's.
want=$(ip rule show 2>/dev/null | awk '$1 == "16000:" && / iif lo / && / fwmark / { $1 = ""; sub(/^ +/, ""); print }' |
    while read -r r; do case "$(tdev "${r##* }")" in rmnet_data*) echo "$r" ;; esac; done)
have=$(ip rule show 2>/dev/null | awk '$1 == "14998:" { $1 = ""; sub(/^ +/, ""); print }')
# No mobile explicit-network rule read (netd between networks, or tables not resolved): leave 14998 as it is.
[ -n "$want" ] || exit 0
echo "$have" | while read -r r; do
    [ -n "$r" ] || continue
    printf '%s\n' "$want" | grep -qxF "$r" || { ip rule del $r priority 14998 2>/dev/null && echo "net route: dropped 14998: $r"; }
done
echo "$want" | while read -r r; do
    [ -n "$r" ] || continue
    printf '%s\n' "$have" | grep -qxF "$r" || { ip rule add $r priority 14998 2>/dev/null && echo "net route: 14998: $r (bound sockets keep their network)"; }
done
exit 0
