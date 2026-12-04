#!/bin/sh

ROOTER=/usr/lib/rooter
ROOTER_LINK="/tmp/links"

log() {
	modlog "Modem Restart/Disconnect $CURRMODEM" "$@"
}

display_top() {
	log "*****************************************************************"
	log "*"
}

display_bottom() {
	log "*****************************************************************"
}


display() {
	local line1=$1
	log "* $line1"
	log "*"
}

pwrtoggle() {
	toggle="0"
	bn=$(cat /tmp/sysinfo/board_name)
	bnx=$(echo "$bn" | grep "mk01k21")
	if [ ! -z "$bnx" ]; then
		i=496
		echo $i > /sys/class/gpio/export
		echo "out" > /sys/class/gpio/gpio$i/direction
		echo "1" > /sys/class/gpio/gpio$i/value
		sleep 5
		echo "0" > /sys/class/gpio/gpio$i/value
		log "Power Toggle"
		toggle="1"
		return
	fi
	bnx=$(echo "$bn" | grep "x3000")
	if [ ! -z "$bnx" -a "$CURRMODEM" = 1 ]; then
		echo "0" > /sys/class/gpio/cellular-control/value
		sleep 2
		echo "1" > /sys/class/gpio/cellular-control/value
		log "Power Toggle"
		toggle="1"
		return
	fi
	bnx=$(echo "$bn" | grep "x750")
	if [ ! -z "$bnx" ]; then
		echo "0" > /sys/class/gpio/pci_power/value
		sleep 2
		echo "1" > /sys/class/gpio/pci_power/value
		log "Power Toggle"
		toggle="1"
		return
	fi
	bnx=$(echo "$bn" | grep "xe300")
	if [ ! -z "$bnx" ]; then
		echo "0" > /sys/class/gpio/lte_power/value
		sleep 2
		echo "1" > /sys/class/gpio/lte_power/value
		log "Power Toggle"
		toggle="1"
		return
	fi
	bnx=$(echo "$bn" | grep "z8102ax-128m")
	if [ ! -z "$bnx" ]; then
		DEV=$(uci get modem.modem$CURRMODEM.device)
		if [ $DEV = "2-1.2" ]; then
			echo "0" > /sys/class/gpio/modem2/value
			sleep 2
			echo "1" > /sys/class/gpio/modem2/value
			log "Power Toggle"
			toggle="1"
		else
			if [ $DEV = "2-1.1" ]; then
				echo "0" > /sys/class/gpio/modem1/value
				sleep 2
				echo "1" > /sys/class/gpio/modem1/value
				log "Power Toggle"
				toggle="1"
			fi
		fi
		
		return
	fi
	bnx=$(echo "$bn" | grep "ws1698")
	if [ ! -z "$bnx" ]; then
		i=460
		echo $i > /sys/class/gpio/export
		echo "out" > /sys/class/gpio/gpio$i/direction
		echo "0" > /sys/class/gpio/gpio$i/value
		sleep 3
		echo "1" > /sys/class/gpio/gpio$i/value
		log "Power Toggle"
		toggle="1"
		return
	fi
	bnx=$(echo "$bn" | grep "wg1602")
	if [ ! -z "$bnx" ]; then
		DEV=$(uci get modem.modem$CURRMODEM.device)
		if [ $DEV = "1-1" ]; then
			echo "0" > /sys/class/gpio/4g1-pwr/value
			sleep 2
			echo "1" > /sys/class/gpio/4g1-pwr/value
		else
			echo "0" > /sys/class/gpio/4g2-pwr/value
			sleep 2
			echo "1" > /sys/class/gpio/4g2-pwr/value
		fi
		log "Power Toggle"
		toggle="1"
		return
	fi
	bnx=$(echo "$bn" | grep "e2600ac-c1")
	if [ ! -z "$bnx" ]; then
		i=523
		echo "0" > /sys/class/gpio/gpio$i/value
		sleep 3
		echo "1" > /sys/class/gpio/gpio$i/value
		log "Power Toggle"
		toggle="1"
		return
	fi
}

usb_rebind() {
	DEV=$(uci -q get modem.modem$CURRMODEM.device)
	case "$DEV" in
		""|usb[0-9]*|[0-9]-0|*[!0-9.-]*) return 1 ;;
	esac
	[ -e "/sys/bus/usb/devices/$DEV" ] || return 1

	# Refuse if this device is shared with, parent of, or child of another modem.
	for M in $(uci show modem 2>/dev/null | grep '=modem$' | cut -d. -f2 | sed 's/^modem//'); do
		[ "$M" = "$CURRMODEM" ] && continue
		ODEV=$(uci -q get modem.modem$M.device)
		[ -z "$ODEV" ] && continue
		[ "$ODEV" = "$DEV" ] && { log "USB rebind skipped: modem $M shares $DEV"; return 1; }
		case "$ODEV" in
			"$DEV".*|"$DEV":*) log "USB rebind skipped: $DEV is parent of modem $M ($ODEV)"; return 1 ;;
		esac
		case "$DEV" in
			"$ODEV".*|"$ODEV":*) log "USB rebind skipped: $DEV is under modem $M ($ODEV)"; return 1 ;;
		esac
	done

	[ -w /sys/bus/usb/drivers/usb/unbind ] || return 1
	[ -w /sys/bus/usb/drivers/usb/bind ] || return 1

	log "USB rebind fallback on $DEV (modem $CURRMODEM only)"
	echo "$DEV" > /sys/bus/usb/drivers/usb/unbind
	sleep 5
	echo "$DEV" > /sys/bus/usb/drivers/usb/bind
	return 0
}

ifname1="ifname"
if [ -e /etc/newstyle ]; then
	ifname1="device"
fi

CURRMODEM=$1
empty=$(uci -q get modem.modem$CURRMODEM.empty)
if [ "$empty" = "1" ]; then
	exit 0
fi
CPORT=$(uci -q get modem.modem$CURRMODEM.commport)
INTER=$(uci get modem.modeminfo$CURRMODEM.inter)

jkillall chkconn.sh
# restart
echo "0" > /tmp/usbwait
uVid=$(uci get modem.modem$CURRMODEM.uVid)
uPid=$(uci get modem.modem$CURRMODEM.uPid)

PRESERVE=$(uci -q get modem.modeminfo$CURRMODEM.preserve)
[ -z "$PRESERVE" ] && PRESERVE=1
if [ "$PRESERVE" = "1" ]; then
	# Read-only check: is the modem still carrying a live session?
	# If so, do NOT hard-reset it (AT+CFUN=1,1 / AT+QPOWD) — just bounce netifd.
	ALREADY=0
	MATCH="$(uci -q get modem.modem$CURRMODEM.maxcontrol | cut -d/ -f3- | xargs dirname 2>/dev/null)"
	if [ -n "$MATCH" ]; then
		OX="$(for a in /sys/class/net/*; do readlink $a; done | grep "$MATCH")"
		ifname=$(basename $OX 2>/dev/null)
		if [ -n "$ifname" ] && [ -d /sys/class/net/$ifname ]; then
			[ "$(cat /sys/class/net/$ifname/operstate 2>/dev/null)" = "up" ] && ALREADY=1
			[ -n "$(ip -o addr show dev $ifname 2>/dev/null | grep -v " fe80::")" ] || ALREADY=0
		fi
	fi
	if [ "$ALREADY" = "1" ]; then
		# The shortcut only bounces wan$INTER. An IPv6-only PDP is served by
		# a CLAT whose tunlink is not wan$INTER, so this cannot rebuild the
		# path #21 loses; force the full rebuild instead. pdptype covers ECM;
		# the live check also covers QMI/MBIM where it can be unset.
		PDPT=$(uci -q get modem.modem$CURRMODEM.pdptype)
		LIVEIF=$(uci -q get modem.modem$CURRMODEM.interface)
		V6ONLY=0
		[ "$PDPT" = "IPV6" ] && V6ONLY=1
		if [ "$V6ONLY" = "0" ] && [ -n "$LIVEIF" ]; then
			if [ -z "$(ip -o -4 addr show dev "$LIVEIF" 2>/dev/null | grep ' inet ' | grep -v ' inet 169\.254\.')" ] \
				&& [ -n "$(ip -o -6 addr show dev "$LIVEIF" 2>/dev/null | grep 'scope global')" ]; then
				V6ONLY=1
			fi
		fi
		if [ "$V6ONLY" = "1" ]; then
			log "Preserve: IPv6-only PDP needs a full rebuild — ignoring the shortcut"
			ALREADY=0
		fi
	fi
	if [ "$ALREADY" = "1" ]; then
		log "Preserve: modem still connected ($ifname) — skipping hard reset"
		rm -f /tmp/usbwait
		ifdown wan$INTER
		ifup wan$INTER
		exit 0
	fi
fi

proto=$(uci -q get modem.modem$CURRMODEM.proto)
if [ "$proto" = 91 ]; then
	lspci -k > /tmp/mhipci
	while IFS= read -r line; do
		dev=$(echo "$line" | grep "Device")
		if [ -z "$dev" ]; then
			dev=$(echo "$line" | grep "SDX55")
		fi
		if [ ! -z "$dev" ]; then
			read -r line
			kd=$(echo "$line" | grep "Kernel driver")
			if [ -z "$kd" ]; then
				read -r line
			fi
			mhi=$(echo "$line" | grep "mhi-pci-generic")
			if [ ! -z "$mhi" ]; then
				dev=$(echo "$dev" | tr " " "," | cut -d, -f1)
				size=${#dev}
				if [ "$size" -eq 7 ]; then
					pcinum="0000:$dev"
				else
					pcinum="$dev"
				fi
				break			
			fi
		fi
	done < /tmp/mhipci
	echo 1 > /tmp/gotpcie1
	#echo "1" > /sys/bus/pci/devices/$pcinum/remove
	log "PCi Remove"
	#sleep 20
	rm /tmp/usbwait
else
	RC=0
	if [ $uVid != "2c7c" ]; then
		if [ $uVid = "0e8d" -o $uVid = "8087" -o $uVid = "2cb7" -o $uVid = "1508" ]; then
			if [ ! -z "$CPORT" ]; then
				ATCMDD="AT+CFUN=15"
				OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
				RC=$?
			fi
		else
			if [ ! -z "$CPORT" ]; then
				ATCMDD="AT+CFUN=1,1"
				OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
				RC=$?
			fi
		fi
	else
		if [ ! -z "$CPORT" ]; then
			ATCMDD="AT+QPOWD=0"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
			ATCMDD="AT+CFUN=1,1"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
			RC=$?
		fi
	fi
	FAILED=0
	[ "$RC" -ne 0 ] && FAILED=1
	case "$OX" in
		*"Can't open device"*) FAILED=1 ;;
	esac
	if [ "$FAILED" = "1" ]; then
		log "Hard modem reset FAILED rc=$RC $OX - attempting recovery"
		RESET_FAILED=1
		pwrtoggle
		if [ "$toggle" != "1" ]; then
			usb_rebind
		fi
	else
		log "Hard modem reset done $OX"
		pwrtoggle
	fi
fi

uci delete modem.modeminfo$CURRMODEM
uci set modem.modeminfo$CURRMODEM=minfo$CURRMODEM
uci commit modem

ifdown wan$INTER
$ROOTER/connect/retire_clat.sh "$INTER"
uci delete network.wan$CURRMODEM
uci set network.wan$CURRMODEM=interface
uci set network.wan$CURRMODEM.proto=dhcp
uci set network.wan$CURRMODEM.${ifname1}="wan"$CURRMODEM
uci set network.wan$CURRMODEM.metric=$CURRMODEM"0"
uci commit network
/etc/init.d/network reload

if [ -e $ROOTER/modem-led.sh ]; then
	$ROOTER/modem-led.sh $CURRMODEM 0
fi
while [ -e /tmp/usbwait ]
	do
		sleep 5
	done
if [ "$proto" = 91 ]; then
	log "Clean Up"
	rm -f /tmp/gotpcie1
	SMS=$(uci get modem.modem$CURRMODEM.sms)
	if [ $SMS = 1 ]; then
		if [ -e /usr/lib/sms/stopsms ]; then
			/usr/lib/sms/stopsms $CURRMODEM
		fi
	fi
	PID=$(ps |grep "getsignal$CURRMODEM" | grep -v grep |head -n 1 | awk '{print $1}')
	kill -9 $PID
	rm -f $ROOTER_LINK/getsignal$CURRMODEM
	PID=$(ps |grep "reconnect$CURRMODEM" | grep -v grep |head -n 1 | awk '{print $1}')
	kill -9 $PID
	rm -f $ROOTER_LINK/reconnect$CURRMODEM
	PID=$(ps |grep "create_proto$CURRMODEM" | grep -v grep |head -n 1 | awk '{print $1}')
	kill -9 $PID
	rm -f $ROOTER_LINK/create_proto$CURRMODEM
	PID=$(ps |grep "processsms$CURRMODEM" | grep -v grep |head -n 1 | awk '{print $1}')
	kill -9 $PID
	rm -f $ROOTER_LINK/processsms$CURRMODEM
	PID=$(ps |grep "con_monitor$CURRMODEM" | grep -v grep |head -n 1 | awk '{print $1}')
	kill -9 $PID
	rm -f $ROOTER_LINK/con_monitor$CURRMODEM
	if [ -e /usr/lib/gps/gpskill.sh ]; then
		/usr/lib/gps/gpskill.sh $CURRMODEM
	fi
	PID=$(ps |grep "chkconn1.sh" | grep -v grep |head -n 1 | awk '{print $1}')
	kill -9 $PID
	PID=$(ps |grep "create-mhi.sh" | grep -v grep |head -n 1 | awk '{print $1}')
	kill -9 $PID
	$ROOTER/signal/status.sh $CURRMODEM "No Modem Present"
	$ROOTER/log/logger "Disconnect (Removed) Modem #$CURRMODEM"
	display_top; display "Remove : $DEVICENAME : Modem $CURRMODEM"; display_bottom
	check_all_empty
	rm -f /tmp/usbwait
	rm -f /tmp/mdown$CURRMODEM
	rm -f /tmp/msimdata$CURRMODEM
	rm -f /tmp/msimnum$CURRMODEM
	rm -f /tmp/modgone
	rm -f /tmp/bmask
	rm -f /tmp/simpin$CURRMODEM
	rm -f /tmp/simpinok$CURRMODEM
	sleep 2
	#echo "1" > /sys/bus/pci/rescan
	log "Rescan"
	/usr/lib/rooter/mhi/create-pci.sh &
	sleep 2

fi

[ "$RESET_FAILED" = "1" ] && exit 1