#!/bin/sh
# Single data-path check for one modem.
#
# Read-only: never changes uci, routing or link state. Exit 0 means the data
# path the profile promises is usable; exit 1 means it is not.
#
# usage: datacheck.sh <modem-number> [--tries N] [--timeout S] [--any] [--quiet]
#
#   --any   pass when any family answers (connect-time check: "no data at all")
#   default strict per-profile check used by the connection monitor.
#
# Family policy (see POTENTIAL-BUGS.md #21):
#   IPv4 on the modem interface -> IPv4 is required. This covers IPv4-only,
#     IPv4+IPv6 and any live dual-stack PDP. IPv6 is probed and logged but not
#     enforced, so a flaky v6 cannot force a reconnect loop on a working link.
#   No IPv4 on the modem interface, global IPv6 -> IPv6-only PDP. The only IPv4
#     egress is the CLAT, so IPv6 on the modem interface AND IPv4 through the
#     CLAT are both required. A missing CLAT is a failure: that is exactly the
#     silent outage #21 shipped with.
#   pdptype is a hint, not the source of truth; the live addresses decide.
#
# Track IPs come from modem.pinginfo$N.trackip. If none is configured for a
# family that must be probed, a literal address is used instead of refusing to
# test (the old "Missing Tracking IP" exit).

CURRMODEM=$1
[ -n "$CURRMODEM" ] || exit 1
shift

TRIES=1
TIMEOUT_OVERRIDE=""
QUIET=0
ANY=0
while [ $# -gt 0 ]; do
	case "$1" in
		--tries) TRIES="$2"; shift 2 ;;
		--timeout) TIMEOUT_OVERRIDE="$2"; shift 2 ;;
		--any) ANY=1; shift ;;
		--quiet) QUIET=1; shift ;;
		*) shift ;;
	esac
done
case "$TRIES" in ''|*[!0-9]*) TRIES=1 ;; esac
[ "$TRIES" -ge 1 ] || TRIES=1

log() {
	[ "$QUIET" = 1 ] && return 0
	modlog "Data Check $CURRMODEM" "$@"
}

IFNAME=$(uci -q get modem.modem$CURRMODEM.interface)
PDPT=$(uci -q get modem.modem$CURRMODEM.pdptype)
INTER=$(uci -q get modem.modem$CURRMODEM.inter)
if [ -z "$INTER" ]; then
	INTER=$(uci -q get modem.modeminfo$CURRMODEM.inter)
fi
case "$INTER" in
	''|0) INTER=$CURRMODEM ;;
esac

if [ -z "$IFNAME" ]; then
	log "No modem interface"
	exit 1
fi

RELIAB=$(uci -q get modem.pinginfo$CURRMODEM.reliability)
COUNT=$(uci -q get modem.pinginfo$CURRMODEM.count)
PINGWAIT=$(uci -q get modem.pinginfo$CURRMODEM.pingwait)
PACKETSIZE=$(uci -q get modem.pinginfo$CURRMODEM.packetsize)
RELIAB=${RELIAB:-1}
COUNT=${COUNT:-1}
PINGWAIT=${TIMEOUT_OVERRIDE:-${PINGWAIT:-3}}
PACKETSIZE=${PACKETSIZE:-56}
case "$COUNT" in ''|*[!0-9]*) COUNT=1 ;; esac
case "$PINGWAIT" in ''|*[!0-9]*) PINGWAIT=3 ;; esac
case "$PACKETSIZE" in ''|*[!0-9]*) PACKETSIZE=56 ;; esac
case "$RELIAB" in ''|*[!0-9]*) RELIAB=1 ;; esac
[ "$RELIAB" -ge 1 ] || RELIAB=1

# Address helpers deliberately go through ip(8) and not /sys, so a device that
# exists without a usable address is not counted as a path. A 169.254/16
# link-local must not count as IPv4: on an IPv6-only PDP it would hide the
# missing CLAT and make the v4 check fail against an address that cannot route.
has4() {
	ip -o -4 addr show dev "$1" 2>/dev/null | grep " inet " | grep -v " inet 169\.254\." | grep -q " inet "
}
has6() {
	ip -o -6 addr show dev "$1" 2>/dev/null | grep "inet6" | grep -q "scope global"
}

# The CLAT interface is named CLAT<n> (hostless, qmi.sh and mbim.sh all use
# that name), but the netdev that actually carries 192.0.0.1/32 is 464-CLAT<n>
# (proto_464xlat_setup links "464-$cfg"). Accept the bare name too, plus the
# netifd auto-CLAT names, so neither naming can make a live path look dead.
CLAT=""
for d in "464-CLAT$INTER" "464-clat$INTER" "CLAT$INTER" "clat$INTER" \
	"464-wan${INTER}_6_4" "wan${INTER}_6_4"; do
	if has4 "$d"; then
		CLAT="$d"
		break
	fi
done

WAN4=""
WAN6=""
has4 "$IFNAME" && WAN4="$IFNAME"
has6 "$IFNAME" && WAN6="$IFNAME"

V4DEV=""
V6DEV=""
REQ4=0
REQ6=0
if [ "$ANY" = 1 ]; then
	# Any answer in any family means the link is carrying traffic.
	V4DEV="$CLAT"
	[ -z "$V4DEV" ] && V4DEV="$WAN4"
	V6DEV="$WAN6"
elif [ -n "$CLAT" ]; then
	# An existing CLAT means the PDP is IPv6-only: ROOter retires it whenever
	# the PDP carries a real IPv4. Trust it over a stale v4 lease on the modem
	# interface, which cannot route on an IPv6-only bearer. IPv4 through the
	# CLAT is the data path; v6 is logged, not enforced (v4 already rides v6).
	V4DEV="$CLAT"
	V6DEV="$WAN6"
	REQ4=1
elif [ -n "$WAN4" ]; then
	V4DEV="$WAN4"
	V6DEV="$WAN6"
	REQ4=1
else
	# No CLAT and no IPv4: an IPv6-only PDP with no IPv4 egress is the #21
	# failure, not a healthy link.
	if [ -n "$WAN6" ]; then
		log "IPv6-only PDP but no CLAT on $IFNAME - no IPv4 data path"
		exit 1
	fi
fi

if [ -z "$V4DEV" ] && [ -z "$V6DEV" ]; then
	log "No usable address on $IFNAME (pdptype=${PDPT:-auto})"
	exit 1
fi

TRACKED=$(uci -q get modem.pinginfo$CURRMODEM.trackip)
V4T=""
V6T=""
for t in $TRACKED; do
	case "$t" in
		*:*) V6T="$V6T $t" ;;
		*)   V4T="$V4T $t" ;;
	esac
done
if [ -n "$V4DEV" ] && [ -z "$V4T" ]; then
	V4T=" 1.1.1.1"
fi
if [ -n "$V6DEV" ] && [ -z "$V6T" ]; then
	V6T=" 2606:4700:4700::1111"
fi

if [ "$ANY" = 1 ]; then
	MODE="any"
elif [ -n "$CLAT" ] && [ "$V4DEV" = "$CLAT" ]; then
	MODE="clat"
elif [ "$REQ4" = 1 ]; then
	MODE="v4"
else
	MODE="v6"
fi

# Reliability counts targets in the families that are actually required, so an
# optional v6 target cannot make reliability=2 fail an otherwise good link.
V4N=0
for t in $V4T; do V4N=$((V4N+1)); done
V6N=0
for t in $V6T; do V6N=$((V6N+1)); done

try=1
while [ "$try" -le "$TRIES" ]; do
	OK4=0
	OK6=0
	UP=0
	UPREQ=0

	if [ -n "$V4DEV" ]; then
		for t in $V4T; do
			if ping -4 -I "$V4DEV" -c "$COUNT" -W "$PINGWAIT" -s "$PACKETSIZE" -q "$t" >/dev/null 2>&1; then
				OK4=$((OK4+1))
				UP=$((UP+1))
			fi
		done
	fi
	if [ -n "$V6DEV" ]; then
		for t in $V6T; do
			if ping -6 -I "$V6DEV" -c "$COUNT" -W "$PINGWAIT" -s "$PACKETSIZE" -q "$t" >/dev/null 2>&1; then
				OK6=$((OK6+1))
				UP=$((UP+1))
			fi
		done
	fi

	[ "$REQ4" = 1 ] && UPREQ=$((UPREQ+OK4))
	[ "$REQ6" = 1 ] && UPREQ=$((UPREQ+OK6))
	NREQ=0
	[ "$REQ4" = 1 ] && NREQ=$((NREQ+V4N))
	[ "$REQ6" = 1 ] && NREQ=$((NREQ+V6N))

	WANT=$RELIAB
	[ "$WANT" -gt "$NREQ" ] && WANT=$NREQ
	[ "$WANT" -ge 1 ] || WANT=1

	GOOD=1
	if [ "$ANY" = 1 ]; then
		[ "$UP" -ge 1 ] || GOOD=0
	else
		[ "$UPREQ" -ge "$WANT" ] || GOOD=0
		[ "$REQ4" = 1 ] && [ "$OK4" -eq 0 ] && GOOD=0
		[ "$REQ6" = 1 ] && [ "$OK6" -eq 0 ] && GOOD=0
	fi

	if [ "$GOOD" = 1 ]; then
		log "Data path up ($MODE v4=$OK4/${V4DEV:-none} v6=$OK6/${V6DEV:-none} pdptype=${PDPT:-auto})"
		exit 0
	fi

	if [ "$try" -lt "$TRIES" ]; then
		sleep 3
	fi
	try=$((try+1))
done

log "Data path down ($MODE v4=$OK4/${V4DEV:-none} v6=$OK6/${V6DEV:-none} pdptype=${PDPT:-auto} reliability=$RELIAB)"
exit 1
