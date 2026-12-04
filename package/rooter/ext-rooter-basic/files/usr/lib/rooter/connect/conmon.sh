#!/bin/sh
. /lib/functions.sh

ROOTER=/usr/lib/rooter
ROOTER_LINK="/tmp/links"

log() {
	modlog "Connection Monitor $CURRMODEM" "$@"
}


pingtest(){
	UPDWN="0"
	score_up=$UP
	score_dwn=$DOWN
	while true; do
		if $ROOTER/connect/datacheck.sh $CURRMODEM --quiet; then
			score_dwn=$DOWN
			score_up=$((score_up-1))
			if [ $score_up -le 0 ]; then
				UPDWN="0"
				break
			fi
		else
			score_up=$UP
			score_dwn=$((score_dwn-1))
			if [ $score_dwn -le 0 ]; then
				UPDWN="1"
				break
			fi
		fi
		sleep $INTERVAL
	done
	if [ $UPDWN = "1" ]; then # failed ping test
		RESTART=1
	else
		echo 'MONSTAT="'"UP ($CURSOR) (using Ping Test)"'"' > /tmp/monstat$CURRMODEM
		RESTART=0
	fi
}

restart() {
	if [ $ACTIVE = "2" ]; then 
		touch /etc/banner && reboot -f
	else
		/usr/lib/rooter/luci/restart.sh $CURRMODEM 11
		exit 0
	fi
}

CURRMODEM=$1
CURSOR="-"
ACTIVE=$(uci -q get modem.pinginfo$CURRMODEM.alive)
if [ "$ACTIVE" = "0" ]; then
	echo 'MONSTAT="'"Disabled"'"' > /tmp/monstat$CURRMODEM
	CP=$(uci -q get ping.ping.enable)
	if [ "$CP" = "1" ]; then
		echo 'MONSTAT="'"Custom Ping Test"'"' > /tmp/monstat$CURRMODEM
	fi
	exit
fi
sleep 5
IFNAME=$(uci get modem.modem$CURRMODEM.interface)
TIMEOUT=$(uci get modem.pinginfo$CURRMODEM.pingwait)
INTERVAL=$(uci get modem.pinginfo$CURRMODEM.pingtime)
RELIAB=$(uci get modem.pinginfo$CURRMODEM.reliability)
DOWN=$(uci get modem.pinginfo$CURRMODEM.down)
UP=$(uci get modem.pinginfo$CURRMODEM.up)
COUNT=$(uci get modem.pinginfo$CURRMODEM.count)
PACKETSIZE=$(uci get modem.pinginfo$CURRMODEM.packetsize)
# A custom profile may not carry every monitoring option. An empty down/up
# makes the score counter start at 0 and never reach the other side, so the
# test can never trigger a restart; default them instead of looping forever.
TIMEOUT=${TIMEOUT:-2}
INTERVAL=${INTERVAL:-10}
RELIAB=${RELIAB:-1}
DOWN=${DOWN:-3}
UP=${UP:-3}
COUNT=${COUNT:-1}
PACKETSIZE=${PACKETSIZE:-56}
INTER=$(uci -q get modem.modem$CURRMODEM.inter)
if [ -z "$INTER" ]; then
	INTER=$(uci -q get modem.modeminfo$CURRMODEM.inter)
fi
if [ -z "$INTER" -o "$INTER" = "0" ]; then
	INTER=$CURRMODEM
fi

cnt=1
while [ true ]; do
	mw=$(uci -q get mwan3.wan$INTER.enabled)
	if [ "$mw" = "1" ]; then
		status=$(cat /tmp/run/mwan3track/wan$INTER/STATUS)
		# nil
		# connecting
		# online
		# disconnecting
		# offline
		if [ "$status" = "connecting" ]; then
			echo 'MONSTAT="'"Connecting)"'"' > /tmp/monstat$CURRMODEM
		fi
		if [ "$status" = "disconnecting" -o "$status" = "offline" ]; then
			if [ "$cnt" -gt 2 ]; then
				uci set mwan3.wan$INTER.enabled='0'
				uci commit mwan3
				echo 'MONSTAT="'"DOWN Bad Ping)"'"' > /tmp/monstat$CURRMODEM
				log "Down Bad Ping"
				restart
				cnt=1
			else
				log "Bad Ping x $cnt"
				cnt=$((cnt+1))
			fi
		else
			echo 'MONSTAT="'"UP ($CURSOR) (using MWan3)"'"' > /tmp/monstat$CURRMODEM
			cnt=1
			if [ $CURSOR = "-" ]; then
				CURSOR="+"
			else
				CURSOR="-"
			fi
		fi
		sleep 10
	else
		CP=$(uci -q get ping.ping.enable)
		if [ "$CP" = "1" ]; then
			echo 'MONSTAT="'"Custom Ping Test"'"' > /tmp/monstat$CURRMODEM
			sleep 60
		else
			# check to see if modem iface has an IP address, if not try a reconnect
			OX=$(ip address show $IFNAME 2>&1)
			ip4=$(echo "$OX" | grep 'inet ' | cut -d' ' -f6)
			ip6=$(echo "$OX" | grep 'inet6' | grep global | cut -d' ' -f6)
			if [ -z "$ip4" -a -z "$ip6" ]; then
	log "No IP Address, Exiting"
				echo 'MONSTAT="'"DOWN (no IP address)"'"' > /tmp/monstat$CURRMODEM
				/usr/lib/rooter/luci/restart.sh $CURRMODEM 11
				exit 0
			fi
			pingtest
			if [ $RESTART = "1" ]; then  # fail first ping test
	log "Bad Ping Test, Restart"
				echo 'MONSTAT="'"DOWN Bad Ping)"'"' > /tmp/monstat$CURRMODEM
				restart
			fi
			if [ $CURSOR = "-" ]; then
				CURSOR="+"
			else
				CURSOR="-"
			fi
			sleep $INTERVAL
		fi
	fi
done