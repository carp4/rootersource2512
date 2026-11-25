#!/bin/sh
# Retire the 464XLAT (CLAT) interface for one modem WAN index.
#
# Shared by the disconnect/reconnect/mode-change paths so a stale CLAT cannot
# survive a PDP or SIM change. The evidence-based add/retire/leave decision
# stays in create_hostless.sh; this helper only tears down.
#
# Usage: retire_clat.sh <wan index>
# Idempotent: safe to call when CLAT<n> does not exist.

INTER="$1"

[ -n "$INTER" ] || exit 0
case "$INTER" in
	*[!0-9]*) exit 0 ;;
esac

ifdown "CLAT$INTER" >/dev/null 2>&1

if [ -e /etc/config/mwan3 ]; then
	uci set mwan3.wan$INTER.enabled=1
	uci set mwan3.wan${INTER}_6.enabled=1
	uci set mwan3.CLAT$INTER.enabled=0
	uci commit mwan3
	/usr/sbin/mwan3 restart
fi

exit 0
