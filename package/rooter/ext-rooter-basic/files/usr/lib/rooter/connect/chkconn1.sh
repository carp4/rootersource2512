#!/bin/sh

ROOTER=/usr/lib/rooter

log() {
	modlog "Check Connection $CURRMODEM" "$@"
}

CURRMODEM=$1

watch=$(uci -q get modem.modem$CURRMODEM.watchdog)
if [ -z "$watch" ]; then
	watch="0"
fi
if [ "$watch" = "0" ]; then
	log "Check Conn running"
	if [ -e /usr/lib/autoapn/apn.data ]; then
		timeout=10
	else
		if [ -e /usr/lib/country/mccdata ]; then
			timeout=10
		else
			timeout=7
		fi
	fi
	# While a connect script owns the modem, do not restart it underneath:
	# CLAT setup and the connect-time data check can outlast the countdown.
	# Wait for it, but never longer than 15 extra cycles (300s).
	waitcnt=0
	while [ $timeout -ge 0 ]; do
		conn=$(uci -q get modem.modem$CURRMODEM.connected)
		if [ "$conn" = '1' ]; then
			log "Connection Watchdog - Normal Exit"
			exit 0
		fi
		if ps w | grep -q "create_proto$CURRMODEM "; then
			waitcnt=$((waitcnt+1))
			log "connect script running ($waitcnt/15)"
			if [ "$waitcnt" -ge 15 ]; then
				log "connect script still running after 300s"
				break
			fi
			sleep 20
			continue
		fi
		log "$timeout"
		timeout=$((timeout-1))
		sleep 20
	done
	log "Modem Restart"
	$ROOTER/luci/restart.sh $CURRMODEM 11
fi