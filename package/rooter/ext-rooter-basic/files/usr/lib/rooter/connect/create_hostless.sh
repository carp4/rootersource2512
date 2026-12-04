#!/bin/sh

ROOTER=/usr/lib/rooter
ROOTER_LINK="/tmp/links"

log() {
	modlog "Create Hostless Connection $CURRMODEM" "$@"
}

ifname1="ifname"
if [ -e /etc/newstyle ]; then
	ifname1="device"
fi

IPv6_decTOhex () {
    local ipv6_dec=$1
    local ipv6_hex
    local dec_nb h_part l_part

    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16
    do
       dec_nb=$(echo $ipv6_dec | awk -F '.' '{print $'$i'}')
       h_part=$(echo $(($dec_nb/16)))
       l_part=$(echo $(($dec_nb%16)))
       ipv6_hex=$ipv6_hex$(printf '%x' $h_part)
       ipv6_hex=$ipv6_hex$(printf '%x' $l_part)
       [ $(($i%2)) -eq 0 -a $i -lt 16 ] && ipv6_hex=$ipv6_hex':'
    done

    echo $ipv6_hex
}

subnet_calc () {
    local IPaddr=$1
    local A B C D 
    local x y netaddr res subnet gateway

    A=$(echo $IPaddr | awk -F '.' '{print $1}')
    B=$(echo $IPaddr | awk -F '.' '{print $2}')
    C=$(echo $IPaddr | awk -F '.' '{print $3}')
    D=$(echo $IPaddr | awk -F '.' '{print $4}')

    x=1
    y=4
    netaddr=$((y-1))
    res=$((D%y))

    while [ $res -eq 0 ] || [ $res -eq $netaddr ]
    do
        x=$((x+1))
        y=$((y*2))
        netaddr=$((y-1))
        res=$((D%y))
    done

    subnet=$((31-x))
    gateway=$((D/y))
    [ $res -eq 1 ] && gateway=$((gateway*y+2)) || gateway=$((gateway*y+1))
    echo $subnet $A.$B.$C.$gateway
}

prefix_to_mask () {
    local p=$1
    local out=""
    local octet val

    case "$p" in
    ''|*[!0-9]*) echo ""; return ;;
    esac
    if [ "$p" -gt 32 ]; then
        echo ""
        return
    fi

    for octet in 1 2 3 4; do
        if [ "$p" -ge 8 ]; then
            val=255
            p=$((p-8))
        else
            val=0
            [ "$p" -gt 0 ] && val=$((256 - (1 << (8 - p))))
            p=0
        fi
        out="$out${out:+.}$val"
    done

    echo "$out"
}

IPversion () {

    local addr
    local version=NULL

    addr=$(echo $1 | tr -c -d '.' | wc -c)
    [ $addr -eq 3 ] && version='IPv4'
    [ $addr -eq 15 ] && version='IPv6'

    echo $version
}

handle_timeout(){
	local wget_pid="$1"
	local count=0
	ps | grep -v grep | grep $wget_pid
	res="$?"
	while [ "$res" = 0 -a $count -lt "$((TIMEOUT))" ]; do
		sleep 1
		count=$((count+1))
		ps | grep -v grep | grep $wget_pid
		res="$?"
	done

	if [ "$res" = 0 ]; then
		log "Killing process on timeout"
		kill "$wget_pid" 2> /dev/null
		ps | grep -v grep | grep $wget_pid
		res="$?"
		if [ "$res" = 0 ]; then
			log "Killing process on timeout"
			kill -9 $wget_pid 2> /dev/null
		fi
	fi
}

check_apn() {
	IPVAR="IP"
	local COMMPORT="/dev/ttyUSB"$CPORT
	if [ -e /etc/nocops ]; then
		echo "0" > /tmp/block
	fi
	ATCMDD="AT+CGDCONT=?"
	OX=$($ROOTER/gcom/gcom-locked "$COMMPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
	[ "$PDPT" = "0" ] && PDPT=""
	for PDP in "$PDPT" IPV4V6; do
		if [[ "$(echo $OX | grep -o "$PDP")" ]]; then
			IPVAR="$PDP"
			break
		fi
	done
	if [ "$IPVAR" = "IPV4" ]; then
		IPVAR="IP"
	fi
	uci set modem.modem$CURRMODEM.pdptype=$IPVAR
	uci commit modem

	log "PDP Type selected in the Connection Profile: \"$PDPT\", active: \"$IPVAR\""

	if [ "$idV" = "12d1" ]; then
		CFUNOFF="0"
	else
		CFUNOFF="4"
	fi
	ATCMDD="AT+CGDCONT?;+CFUN?"
	OX=$($ROOTER/gcom/gcom-locked "$COMMPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
	CGDCONT2=$(echo $OX | grep "+CGDCONT: 2,")
	if [ -z "$CGDCONT2" ]; then
		ATCMDD="AT+CGDCONT=2,\"$IPVAR\",\"ims\""
		OXy=$($ROOTER/gcom/gcom-locked "$COMMPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
	fi
	CGDCONT=$(echo $OX | grep -o "$CID,[^,]\+,[^,]\+,[^,]\+,0,0,1")
	IPCG=$(echo $CGDCONT | cut -d, -f4)
	if [ "$CGDCONT" == "$CID,\"$IPVAR\",\"$NAPN\",$IPCG,0,0,1" ]; then
		if [ -z "$(echo $OX | grep -o "+CFUN: 1")" ]; then
			OX=$($ROOTER/gcom/gcom-locked "$COMMPORT" "run-at.gcom" "$CURRMODEM" "AT+CFUN=1")
			log "$OX"
		fi
	else
		ATCMDD="AT+CGDCONT=$CID,\"$IPVAR\",\"$NAPN\",,0,0,1"
		OX=$($ROOTER/gcom/gcom-locked "$COMMPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		OX=$($ROOTER/gcom/gcom-locked "$COMMPORT" "run-at.gcom" "$CURRMODEM" "AT+CFUN=$CFUNOFF")
		OX=$($ROOTER/gcom/gcom-locked "$COMMPORT" "run-at.gcom" "$CURRMODEM" "AT+CFUN=1")
		sleep 5
	fi
}

set_dns() {
	local pDNS1=$(uci -q get modem.modeminfo$CURRMODEM.dns1)
	local pDNS2=$(uci -q get modem.modeminfo$CURRMODEM.dns2)
	local pDNS3=$(uci -q get modem.modeminfo$CURRMODEM.dns3)
	local pDNS4=$(uci -q get modem.modeminfo$CURRMODEM.dns4)

	local aDNS="$pDNS1 $pDNS2 $pDNS3 $pDNS4"
	local bDNS=""

	echo "$aDNS" | grep -o "[[:graph:]]" &>/dev/null
	if [ $? = 0 ]; then
		pdns=0
		for DNSV in $(echo "$aDNS"); do
			if [ "$DNSV" != "0:0:0:0:0:0:0:0" ] && [ -z "$(echo "$bDNS" | grep -o "$DNSV")" ]; then
				if [ ! -z "$(echo "$DNSV" | grep -o ":")" ]; then
					bDNS="$bDNS $DNSV"
					pdns=1
				fi
			fi
			if [ "$DNSV" != "0.0.0.0" ] && [ -z "$(echo "$bDNS" | grep -o "$DNSV")" ]; then
				[ -z "$(echo "$DNSV" | grep -o ".")" ] && continue
				bDNS="$bDNS $DNSV"
				pdns=1
			fi
		done
		if [ "$pdns" = "1" ]; then
			log "Using DNS settings from the Connection Profile $bDNS"
			bDNS=$(echo $bDNS)
			uci set network.wan$INTER.peerdns=0
			uci set network.wan$INTER.dns="$bDNS"
		else
			log "Using Hostless Modem as a DNS relay"
		fi
	else
		log "Using Hostless Modem as a DNS relay"
	fi
}

set_network() {
	uci delete network.wan$INTER
	uci set network.wan$INTER=interface
	uci set network.wan$INTER.proto=dhcp
	uci set network.wan$INTER.${ifname1}=$1
	uci set network.wan$INTER.metric=$INTER"0"
	set_dns
	uci commit network
	sleep 5
}

save_variables() {
	echo 'MODSTART="'"$MODSTART"'"' > /tmp/variable.file
	echo 'WWAN="'"$WWAN"'"' >> /tmp/variable.file
	echo 'USBN="'"$USBN"'"' >> /tmp/variable.file
	echo 'ETHN="'"$ETHN"'"' >> /tmp/variable.file
	echo 'WDMN="'"$WDMN"'"' >> /tmp/variable.file
	echo 'BASEPORT="'"$BASEPORT"'"' >> /tmp/variable.file
}

chcklog() {
	OOX=$1
	CLOG=$(uci -q get modem.modeminfo$CURRMODEM.log)
	if [ $CLOG = "1" ]; then
		log "$OOX"
	fi
}

get_connect() {
	NAPN=$(uci -q get modem.modeminfo$CURRMODEM.apn)
	NAPN2=$(uci -q get modem.modeminfo$CURRMODEM.apn2)
	NAPN3=$(uci -q get modem.modeminfo$CURRMODEM.apn3)
	NUSER=$(uci -q get modem.modeminfo$CURRMODEM.user)
	NPASS=$(uci -q get modem.modeminfo$CURRMODEM.passw)
	NAUTH=$(uci -q get modem.modeminfo$CURRMODEM.auth)
	PDPT=$(uci -q get modem.modeminfo$CURRMODEM.pdptype)
	uci set modem.modem$CURRMODEM.apn="$NAPN"
	uci set modem.modem$CURRMODEM.apn2=$NAPN2
	uci set modem.modem$CURRMODEM.apn3=$NAPN3
	uci set modem.modem$CURRMODEM.user=$NUSER
	uci set modem.modem$CURRMODEM.passw=$NPASS
	uci set modem.modem$CURRMODEM.auth=$NAUTH
	uci set modem.modem$CURRMODEM.pin=$PINC
	uci commit modem
}

get_tty_fix() {
# $1 is fixed ttyUSB or ttyACM port number
	local POS
	POS=`expr 1 + $1`
	CPORT=$(echo "$TTYDEVS" | cut -d' ' -f"$POS" | grep -o "[[:digit:]]\+")
}

# Classify one PDP address token by shape. Emits "4:<addr>" for IPv4,
# "6:<addr>" for IPv6 (hex or 16-octet dotted-decimal), nothing for unknown.
#
# AT+CGPADDR uses the AT+CGPIAF default representation: a 128-bit IPv6 address
# is returned as 16 dotted-decimal octets, not hex. IPv6_decTOhex() converts
# that form. Validate every octet numerically before it runs shell arithmetic.
#
# A blind cut -f2 on a multi-address reply can concatenate fields, so the whole
# token is validated; an unknown shape fails open rather than guessing a
# family (a wrong IPv4 guess would tear down a working CLAT on an IPv6 SIM).
classify_pdp_token() {
	local token="$1"
	local dots octet n

	[ -n "$token" ] || return 0

	dots=$(echo "$token" | tr -cd . | wc -c)

	if [ "$dots" -eq 3 ] || [ "$dots" -eq 15 ]; then
		n=0
		for octet in $(echo "$token" | tr . ' '); do
			n=$((n + 1))
			case "$octet" in
				''|*[!0-9]*) return 0 ;;
			esac
			[ "${#octet}" -le 3 ] || return 0
			[ "$octet" -le 255 ] || return 0
		done
		[ "$n" -eq $((dots + 1)) ] || return 0
		if [ "$dots" -eq 3 ]; then
			echo "4:$token"
		else
			echo "6:$(IPv6_decTOhex "$token")"
		fi
		return 0
	fi

	if [ "$dots" -eq 0 ]; then
		case "$token" in
			''|*[!0-9a-fA-F:]*) return 0 ;;
		esac
		echo "$token" | grep -q ':' || return 0
		echo "$token" | grep -q '[0-9a-fA-F]' || return 0
		echo "6:$token"
		return 0
	fi

	return 0
}

# Run one AT read and say explicitly whether it ran. gcom-locked exits 1
# without touching the modem when /tmp/lockgcom<N> cannot be taken, and then
# prints nothing. An empty reply therefore means "unknown", not "no address":
# callers must be able to tell the two apart.
at_read() {
	_arcnt=0
	while [ "$_arcnt" -lt 3 ]; do
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$1")
		_arc=$?
		if [ "$_arc" -eq 0 ] && [ -n "$OX" ]; then
			AT_READ_FAILED=0
			return 0
		fi
		_arcnt=$((_arcnt+1))
		[ "$_arcnt" -lt 3 ] && sleep 5
	done
	log "AT read unavailable (rc=$_arc): $1"
	OX=""
	AT_READ_FAILED=1
	return 1
}

get_ip() {
	ip4=""
	ip6=""
	if ! at_read "AT+CGPIAF=1,1,1,0;+CGPADDR"; then
		return 0
	fi
	OX=$(echo "$OX" | grep "^+CGPADDR: $CID,")
	first=$(echo "$OX" | cut -d, -f2 | tr -d \")
	is6=$(echo "$first" | grep ":")
	if [ ! -z "$is6" ]; then
		ip4=""
		ip6=$first
	else
		ip6=""
		ip4=$first
		sec=$(echo "$OX" | cut -d, -f3 | tr -d \")
		is6=$(echo "$sec" | grep ":")
		if [ ! -z "$is6" ]; then
			ip6=$sec
		fi
	fi
	# 0.0.0.0 and the all-zero IPv6 are "no address", not addresses: leave
	# them empty so the QMAP fallback and the CLAT gate both apply to them.
	[ "$ip4" = "0.0.0.0" ] && ip4=""
	case "$ip6" in
		""|0000:0000:0000:0000:0000:0000:0000:0000|0:0:0:0:0:0:0:0) ip6="" ;;
	esac
	log "IP address(es) obtained: $ip4 $ip6"
}

check_ip() {
	if [[ $(echo "$ip6" | grep -o "^[23]") ]]; then
	# Global unicast IP acquired
		v6cap=1
	elif [[ $(echo "$ip6" | grep -o "^[0-9a-fA-F]\{1,4\}:") ]]; then
	# non-routable address
		v6cap=2
	else
		v6cap=0
	fi

	if [ -n "$ip6" -a -z "$ip4" ]; then
		log "Running IPv6-only mode"
	fi
}

decide_preserve() {
	# Effective preserve is set by get_profile.sh (default/custom match).
	# Call after get_profile for custom-profile correctness.
	PRESERVE=$(uci -q get modem.modeminfo$CURRMODEM.preserve)
	[ -z "$PRESERVE" ] && PRESERVE=0
	PRESERVED=0
	if [ "$PRESERVE" = "1" ] && [ -n "$ifname" ] && modem_already_connected "$ifname"; then
		PRESERVED=1
	fi
}

modem_already_connected() {
	# Read-only detection: a modem already carrying a live data session
	# (e.g. its own connection manager like qmanager). NEVER runs disruptive
	# AT writes here. Returns 0 = connected, 1 = not proven connected.
	local iface6 addr6 addr4

	# Secondary: netdev L3 check on the ECM data port.
	if [ -n "$1" ]; then
		[ -d /sys/class/net/$1 ] || { log "connected-check: netdev $1 missing"; }
		if [ -d /sys/class/net/$1 ]; then
			if [ "$(cat /sys/class/net/$1/operstate 2>/dev/null)" = "up" ]; then
				addr4=$(ip -4 -o addr show dev $1 2>/dev/null | grep -v " scope host " | grep -v "127.0.0.1")
				addr6=$(ip -6 -o addr show dev $1 2>/dev/null | grep -v " fe80::")
				addr6=$(echo "$addr6" | grep "^[0-9a-fA-F]*: *[23]")
				if [ -n "$addr4" ] || [ -n "$addr6" ]; then
					log "Modem already connected (ECM netdev $1 has live address)"
					return 0
				fi
			fi
		fi
	fi

	# Primary: read-only AT query. Same style as get_ip(). Pure read.
	if [ -n "$CPORT" ]; then
		local OX IPRES ADDR KIND
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "AT+CGPADDR")
		IPRES=""
		for ADDR in $(echo "$OX" | grep "^+CGPADDR:" | cut -d, -f2- | tr -d '"' | tr ',' ' '); do
			KIND=$(classify_pdp_token "$ADDR")
			case "$KIND" in
				4:*|6:*)
					IPRES="${IPRES:+$IPRES }${KIND#*:}"
					;;
			esac
		done
		if [ -n "$IPRES" ]; then
			log "Modem already connected (AT+CGPADDR reports $IPRES)"
			return 0
		fi
	fi

	log "Modem not proven already-connected; proceeding with connection setup"
	return 1
}

addv6() {
	. /lib/functions.sh
	. /lib/netifd/netifd-proto.sh
	log "Adding IPv6 dynamic interface"

	#	config interface 'wan1_6'
	uci set network.wan$INTER"_6"._orig_ifname="@wan$INTER"
	uci set network.wan$INTER"_6"._orig_bridge='false'
	uci set network.wan$INTER"_6".proto='dhcpv6'
	uci set network.wan$INTER"_6".$ifname1="@wan$INTER"
	uci set network.wan$INTER"_6".reqaddress='try'
	uci set network.wan$INTER"_6".iface_464xlat='0'
	uci set network.wan$INTER"_6".reqprefix='60'
	uci set network.wan$INTER"_6".metric=$((INTER*10))
	uci set network.wan$INTER"_6".multipath='off'
	uci set network.wan$INTER"_6".norelease='1'
	TINTER=$INTER
	INTER=$INTER"_6"
	set_dns
	INTER=$TINTER
	uci commit network
	ifup wan$INTER"_6"
}

addclat() {
	# IPv6-only ECM: create the same CLAT<n> dynamic interface QMI/MBIM use.
	# 464xlat.sh derives a per-modem ULA anycast from the name and registers
	# 192.0.0.1/32 so mwan3 2.11 can find an IPv4 source on the tracked device.
	. /lib/functions.sh
	. /lib/netifd/netifd-proto.sh

	# 464xlat needs its tunlink up before the dynamic interface is registered:
	# setup fails with no retry when wan${INTER}_6 is still coming up. The
	# preserved path reaches here ~9 s after addv6() fires ifup, while the
	# cold path has ~165 lines of AT work in between and normally finds it
	# already up. Wait in both paths so CLAT is never created on a down link.
	w6cnt=0
	while ! ifstatus wan${INTER}_6 2>/dev/null | grep -q '"up": true'; do
		w6cnt=$((w6cnt+1))
		if [ "$w6cnt" -ge 30 ]; then
			log "wan${INTER}_6 not up after 30s - not adding CLAT$INTER"
			return 1
		fi
		sleep 1
	done

	log "Adding 464XLAT (CLAT) dynamic interface for IPv6-only modem"

	json_init
	json_add_string name "CLAT$INTER"
	json_add_string proto "464xlat"
	json_add_string tunlink "wan${INTER}_6"
	json_add_string zone "wan"
	json_close_object
	ubus call network add_dynamic "$(json_dump)"

	if [ -e /etc/config/mwan3 ]; then
		uci set mwan3.CLAT$INTER.enabled=1
		uci set mwan3.wan$INTER.enabled=0
		uci commit mwan3
		/usr/sbin/mwan3 restart
	fi

	# Registering the dynamic interface is not the same as getting a usable
	# CLAT: 464xlat can still fail on prefix derivation or a tunlink race.
	# Wait for the device and its 192.0.0.1/32 and return a real result, so a
	# failed CLAT cannot end the connect with "Normal Exit" (#21).
	cnt=0
	clatdev=""
	while [ "$cnt" -lt 10 ]; do
		# The interface is CLAT<n>; the v4 address lives on the 464-CLAT<n>
		# netdev created by proto_464xlat_setup. Check both namings.
		for d in "464-CLAT$INTER" "464-clat$INTER" "CLAT$INTER" "clat$INTER"; do
			if ip -o -4 addr show dev "$d" 2>/dev/null | grep -q "inet 192\.0\.0\.1/32"; then
				clatdev="$d"
				break
			fi
		done
		[ -n "$clatdev" ] && break
		cnt=$((cnt+1))
		sleep 1
	done
	if [ -z "$clatdev" ]; then
		log "CLAT$INTER did not come up after 10s"
		return 1
	fi
	log "CLAT$INTER is up ($clatdev, 192.0.0.1/32)"
	return 0
}

fcc_unlock() {
	VENDOR_ID_HASH="3df8c719"
	ATCMDD="at+gtfcclockgen"
	OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
	CHALLENGE=$(echo "$OX" | grep -o '0x[0-9a-fA-F]\+' | awk '{print $1}')
	 if [ -n "$CHALLENGE" ]; then
        log "Got challenge from modem: $CHALLENGE"
        HEX_CHALLENGE=$(printf "%08x" "$CHALLENGE")
        COMBINED_CHALLENGE="${HEX_CHALLENGE}$(printf "%.8s" "${VENDOR_ID_HASH}")"
        RESPONSE_HASH=$(echo "$COMBINED_CHALLENGE" | xxd -r -p | sha256sum | cut -d ' ' -f 1)
        TRUNCATED_RESPONSE=$(printf "%.8s" "$RESPONSE_HASH")
        RESPONSE=$(printf "%d" "0x$TRUNCATED_RESPONSE")

        log "Sending response to modem: $RESPONSE"
        #UNLOCK_RESPONSE=$(at_command "at+gtfcclockver=$RESPONSE")
		ATCMDD="at+gtfcclockver=$RESPONSE"
		UNLOCK_RESPONSE=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		succ=$(echo "$UNLOCK_RESPONSE" | grep "+GTFCCLOCKVER: 1")
        if [ ! -z "$succ" ]; then
			log "FCC unlock succeeded"
            return
         else
            log "Unlock failed. Got response: $UNLOCK_RESPONSE"
        fi
    else
        log "Failed to obtain FCC challenge. Got: ${RAW_CHALLENGE}"
    fi

}

CURRMODEM=$1

MAN=$(uci -q get modem.modem$CURRMODEM.manuf)
MOD=$(uci -q get modem.modem$CURRMODEM.model)
$ROOTER/signal/status.sh $CURRMODEM "$MAN $MOD" "Connecting"
$ROOTER/log/logger "Attempting to Connect Modem #$CURRMODEM ($MAN $MOD)"

BASEP=$(uci -q get modem.modem$CURRMODEM.baseport)
idV=$(uci -q get modem.modem$CURRMODEM.idV)
idP=$(uci -q get modem.modem$CURRMODEM.idP)
log " "
log "Hostless ID $idV:$idP"
log " "

MATCH="$(uci -q get modem.modem$CURRMODEM.maxcontrol | cut -d/ -f3- | xargs dirname)"
OX=$(for a in /sys/class/tty/*; do readlink $a; done | grep "$MATCH" | tr '\n' ' ' | xargs -r -n1 basename)
TTYDEVS=$(echo "$OX" | grep -o ttyUSB)
if [ $? -ne 0 ]; then
	TTYDEVS=$(echo "$OX" | grep -o ttyACM)
	[ $? -eq 0 ] && ACM=1
fi
echo "$OX" > /tmp/ttyp
$ROOTER/connect/getports.lua
TTYDEVS=$(cat /tmp/ttyp | tr '\n' ' ')
TTYDEVS=$(echo $TTYDEVS)
TTYDEVS=$(echo $TTYDEVS)
if [ -n "$TTYDEVS" ]; then
	log "Modem $CURRMODEM is a parent of $TTYDEVS"
else
	log "No ECM Comm Port"
fi

if [ $idV = 1546 -a $idP = 1146 ]; then
	SP=1
elif [ $idV = 19d2 -a $idP = 1476 ]; then
	SP=2
elif [ $idV = 1410 -a $idP = 9022 ]; then
	SP=3
elif [ $idV = 1410 -a $idP = 9032 ]; then
	SP=3
elif [ $idV = 2cb7 -o $idV = 1508 ]; then
	sleep 5
	log "Fibocom ECM"
	SP=4
elif [ $idV = 2c7c ]; then
	SP=5
elif [ $idV = 12d1 -a $idP = 15c1 ]; then
	SP=6
elif [ $idV = 2cd2 ]; then
	log "MikroTik R11e ECM"
	SP=7
elif [ $idV = 0e8d -a $idP = 7127  ]; then
	log "FM350 ECM"
	SP=8
elif [ $idV = 0e8d -a $idP = 7126  ]; then
	log "FM350 ECM"
	SP=9
elif [ $idV = 0e8d -a $idP = 2028  ]; then
	log "FG370 ECM"
	SP=9
else
	SP=0
fi

log " "
log "Modem Type $SP"
log " "
if [ $SP -gt 0 ]; then
	if [ $SP -eq 3 ]; then
		PORTN=0
	elif [ $SP -eq 4 ]; then
		PORTN=2
	elif [ $SP -eq 5 ]; then
		[ $idP = 6026 ] && PORTN=1 || PORTN=2
	elif [ $SP -eq 6 ]; then
		PORTN=2
	elif [ $SP -eq 7 ]; then
		PORTN=0
	elif [ $SP -eq 8 ]; then
		PORTN=3
	elif [ $SP -eq 9 ]; then
		PORTN=1
	else
		PORTN=1
	fi
	get_tty_fix $PORTN
	lua $ROOTER/common/modemchk.lua "$idV" "$idP" "$CPORT" "$CPORT"
	source /tmp/parmpass

	if [ "$ACM" = 1 ]; then
		ACMPORT=$CPORT
		CPORT="7$ACMPORT"
		ln -fs /dev/ttyACM$ACMPORT /dev/ttyUSB$CPORT
	fi

	log "Modem $CURRMODEM ECM Comm Port : /dev/ttyUSB$CPORT"
	uci set modem.modem$CURRMODEM.commport=$CPORT
	uci commit modem

	# Resolve ifname early for decide_preserve/modem_already_connected.
	ifname="$(if [ "$MATCH" ]; then for a in /sys/class/net/*; do readlink $a; done | grep "$MATCH"; fi | xargs -r basename)"

	$ROOTER/sms/check_sms.sh $CURRMODEM &

	if [ -e /etc/config/wizard ]; then
		wiz=$(uci -q get wizard.basic.wizard)
		if [ "$wiz" = "1" ]; then
			uci set wizard.basic.detect="2"
			uci commit wizard
			exit 0
		fi
		uci set wizard.basic.detect="1"
		uci commit wizard
	fi

	# LED 2 = connecting/working. Set before gettype so the identity/probe
	# window is visible; COMMD 2 does not need interface/profile data.
	if [ -e $ROOTER/modem-led.sh ]; then
		$ROOTER/modem-led.sh $CURRMODEM 2
	fi

	# Early preserve guess: skip first simlock only when modem is already
	# connected. simlock must run before gettype for PIN unlock on locked
	# SIMs, but get_profile must run before final decide_preserve so custom
	# profiles can override preserve. Final decision is made after get_profile.
	EARLY_PRESERVE=$(uci -q get profile.default.preserve)
	[ -z "$EARLY_PRESERVE" ] && EARLY_PRESERVE=$(uci -q get modem.modeminfo$CURRMODEM.preserve)
	[ -z "$EARLY_PRESERVE" ] && EARLY_PRESERVE=1
	EARLY_PRESERVED=0
	if [ "$EARLY_PRESERVE" = "1" ] && [ -n "$ifname" ] && modem_already_connected "$ifname"; then
		EARLY_PRESERVED=1
	fi
	if [ "$EARLY_PRESERVED" != "1" ]; then
		if [ -e $ROOTER/simlock.sh ]; then
			$ROOTER/simlock.sh $CURRMODEM
		fi
	fi

	log "Gathering modem details"
	$ROOTER/common/gettype.sh $CURRMODEM

	$ROOTER/connect/get_profile.sh $CURRMODEM
	decide_preserve

	# If early guess skipped simlock but final decision is not preserved
	# (e.g. custom profile set preserve=0), run simlock now before bring-up.
	if [ "$PRESERVED" != "1" ] && [ "$EARLY_PRESERVED" = "1" ]; then
		if [ ! -e /tmp/simpinok$CURRMODEM ]; then
			if [ -e $ROOTER/simlock.sh ]; then
				$ROOTER/simlock.sh $CURRMODEM
			fi
		fi
	fi

	if [ "$PRESERVED" = "1" ]; then
		log "Sim pin check not required"
		rm -f /tmp/simpin$CURRMODEM
		echo "1" > /tmp/simpinok$CURRMODEM
	fi

	# A preserved session skips the AT-side bring-up below. The preserve
	# branch refreshes the band info itself instead. PRESERVED is decided
	# after get_profile so custom/default profile preserve is effective.
	if [ "$PRESERVED" != "1" ]; then
		if [ -e $ROOTER/connect/preconnect.sh ]; then
			$ROOTER/connect/preconnect.sh $CURRMODEM
		fi

		if [ $SP = 5 ]; then
			clck=$(uci -q get custom.bandlock.cenable$CURRMODEM)
			if [ "$clck" = "1" ]; then
				ear=$(uci -q get custom.bandlock.earfcn$CURRMODEM)
				pc=$(uci -q get custom.bandlock.pci$CURRMODEM)
				ear1=$(uci -q get custom.bandlock.earfcn1$CURRMODEM)
				pc1=$(uci -q get custom.bandlock.pci1$CURRMODEM)
				ear2=$(uci -q get custom.bandlock.earfcn2$CURRMODEM)
				pc2=$(uci -q get custom.bandlock.pci2$CURRMODEM)
				ear3=$(uci -q get custom.bandlock.earfcn3$CURRMODEM)
				pc3=$(uci -q get custom.bandlock.pci3$CURRMODEM)
				cnt=1
				earcnt=$ear","$pc
				if [ "$ear1" != "0" -a $pc1 != "0" ]; then
					earcnt=$earcnt","$ear1","$pc1
					let cnt=cnt+1
				fi
				if [ "$ear2" != "0" -a $pc2 != "0" ]; then
					earcnt=$earcnt","$ear2","$pc2
					let cnt=cnt+1
				fi
				if [ "$ear3" != "0" -a $pc3 != "0" ]; then
					earcnt=$earcnt","$ear3","$pc3
					let cnt=cnt+1
				fi
				earcnt=$cnt","$earcnt
				ATCMDD="at+qnwlock=\"common/4g\""
				OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
				log "$OX"
				if `echo $OX | grep "ERROR" 1>/dev/null 2>&1`
				then
					ATCMDD="at+qnwlock=\"common/lte\",2,$ear,$pc"
				else
					ATCMDD=$ATCMDD","$earcnt
				fi
				OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
				log "Cell Lock $OX"
				sleep 10
			fi
			$ROOTER/connect/bandmask $CURRMODEM 1
			uci commit modem
			if [ -e /usr/lib/rooter/connect/mhi2usb.sh ]; then
				/usr/lib/rooter/connect/mhi2usb.sh $CURRMODEM
			fi
		fi

		if [ $SP = 4 ]; then
			if [ -e /etc/interwave ]; then
				idP=$(uci -q get modem.modem$CURRMODEM.idP)
				idPP=${idP:1:1}
				if [ "$idPP" = "1" ]; then
					ATC="AT+GTRAT=17"
				else
					ATC="AT+XACT=4,2"
				fi
				OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATC")
			fi
			$ROOTER/connect/bandmask $CURRMODEM 2
			uci commit modem
		fi
		if [ $SP = 8 -o  $SP = 9 ]; then
			log "FM350 Unlock Command"
			fcc_unlock
			$ROOTER/connect/bandmask $CURRMODEM 2
			uci commit modem
		fi
	# end of the AT-side bring-up skipped for a preserved session
	fi
fi

if [ -e /usr/lib/gps/gps.sh ]; then
	/usr/lib/gps/gps.sh $CURRMODEM &
fi

if [ $SP -eq 0 ]; then
	$ROOTER/connect/get_profile.sh $CURRMODEM
fi

detect=$(uci -q get modem.modeminfo$CURRMODEM.detect)
if [ "$detect" = "1" ]; then
	log "Stopped after detection"
	exit 0
fi
if [ $SP -gt 0 ]; then
	if [ ! -e /tmp/simpinok$CURRMODEM ]; then
		if [ -e $ROOTER/simlock.sh ]; then
			$ROOTER/simlock.sh $CURRMODEM
		fi
	fi

	if [ -e /tmp/simpin$CURRMODEM ]; then
		log " SIM Error"
		if [ -e $ROOTER/simerr.sh ]; then
			$ROOTER/simerr.sh $CURRMODEM
		fi
		if [ -e /etc/config/wizard]; then
			uci set wizard.basic.detect="2"
			uci commit wizard
		fi
		if [ -e $ROOTER/connect/simreboot.sh ]; then
			$ROOTER/connect/simreboot.sh $CURRMODEM
		fi
		exit 0
	fi

fi

if [ -e $ROOTER/connect/chkconn.sh ]; then
	$ROOTER/connect/chkconn.sh $CURRMODEM &
fi

INTER=$(uci -q get modem.modeminfo$CURRMODEM.inter)
[ $INTER = 5 ] && log "Modem $CURRMODEM disabled in Connection Profile" && exit 1
if [ -z "$INTER" ]; then
	INTER=$CURRMODEM
else
	if [ "$INTER" = 0 ]; then
		INTER=$CURRMODEM
	fi
fi
log "Profile for Modem $CURRMODEM sets interface to WAN$INTER"
OTHER=1
if [ $CURRMODEM = 1 ]; then
	OTHER=2
fi
EMPTY=$(uci -q get modem.modem$OTHER.empty)
if [ "$EMPTY" = 0 ]; then
	OINTER=$(uci -q get modem.modem$OTHER.inter)
	if [ ! -z "$OINTER" ]; then
		if [ $INTER = $OINTER ]; then
			INTER=1
			if [ "$OINTER" = 1 ]; then
				INTER=2
			fi
			log "Switched Modem $CURRMODEM to WAN$INTER as Modem $OTHER is using WAN$OINTER"
		fi
	fi
fi
uci set modem.modem$CURRMODEM.inter=$INTER
uci commit modem
log "Modem $CURRMODEM is using WAN$INTER"

CID=$(uci -q get modem.modeminfo$CURRMODEM.context)
[ -z "$CID" ] && CID=1

log "Checking Network Interface"
ifname="$(if [ "$MATCH" ]; then for a in /sys/class/net/*; do readlink $a; done | grep "$MATCH"; fi | xargs -r basename)"

if [ "$ifname" ]; then
	log "Modem $CURRMODEM ECM Data Port : $ifname"
	set_network "$ifname"
	uci set modem.modem$CURRMODEM.interface=$ifname
	if [ -e $ROOTER/changedevice.sh ]; then
		$ROOTER/changedevice.sh $ifname
	fi
else
	log "Modem $CURRMODEM - No ECM Data Port found"
fi
uci commit modem

#
# Preserve-existing-connection guard.
# If the modem is ALREADY carrying a live data session (its own connection
# manager such as qmanager), do not touch it: no profile APN takeover, no
# AT+CFUN/CGDCONT/CGDCONT writes, no reboot. Just map the ECM data port,
# bring up the netifd interface and let conmon monitor it.
#
PRESERVE=$(uci -q get modem.modeminfo$CURRMODEM.preserve)
[ -z "$PRESERVE" ] && PRESERVE=0
if [ "$PRESERVE" = "1" ] && [ -n "$ifname" ]; then
	if [ "$PRESERVED" = "1" ]; then
		log "Preserving existing modem connection"
		rm -f /tmp/usbwait
		# The AT-side bring-up is skipped for a preserved session, so the
		# band info it normally refreshes is refreshed here instead, with the
		# same call the normal path makes for this modem type.
		case "$SP" in
			4|8|9) $ROOTER/connect/bandmask $CURRMODEM 2 ;;
			5) $ROOTER/connect/bandmask $CURRMODEM 1 ;;
		esac
		uci commit modem
		# ROOter-side post-connect steps run in the SAME order as the normal
		# path (handlettl right after the ECM port is mapped): TTL/HL + CAKE
		# are applied before connection status is flagged. connected=1 is
		# published at the end of this branch, after the mwan3 restart and the
		# PDP/CLAT decision, so the watchdog's 'Normal Exit' cannot precede
		# them (#21).
		# AT-side machinery is never replicated here - the modem already owns
		# the session.
		hostless=$(uci -q get modem.modeminfo$CURRMODEM.hostless)
		$ROOTER/connect/handlettl.sh $CURRMODEM "$hostless" &
		if [ -e $ROOTER/connect/quic_bypass.sh ]; then
			$ROOTER/connect/quic_bypass.sh $CURRMODEM
		fi
		ifup wan$INTER
		# Same bounded wait as addclat(): a positive "up": true with a
		# deadline, so a modem that never answers DHCP ends the connect
		# instead of stalling until chkconn1's 300s cap.
		wcnt=0
		while ! ifstatus wan$INTER 2>/dev/null | grep -q '"up": true'; do
			wcnt=$((wcnt+1))
			if [ "$wcnt" -ge 60 ]; then
				log "wan$INTER did not come up after 60s - no DHCP lease on ${ifname:-wan$INTER}"
				uci set modem.modem$CURRMODEM.connected=0
				uci commit modem
				exit 0
			fi
			sleep 1
		done
		# IPv6 helper for the preserved connection, mirroring the normal-path
		# addv6(): the modem already carries its own data session, and wanN_6
		# (dhcpv6 @wanN) is what gold exposes for IPv6 + mwan3 tracking. The
		# _6 placeholder interface is already created by initialize.sh; this
		# converts it to dhcpv6 and brings it up with the same uci block.
		addv6
		wan_ip=$(expr "`ifstatus wan$INTER | grep '"nexthop":'`" : '.*"nexthop": "\(.*\)"')
		if [ $? -ne 0 ] ; then
			wan_ip=192.168.0.1
		fi
		uci set modem.modem$CURRMODEM.ip=$wan_ip
		uci commit modem
		$ROOTER/log/logger "HostlessModem #$CURRMODEM preserved (already connected) with IP $wan_ip"
		PROT=5
		ln -s $ROOTER/signal/modemsignal.sh $ROOTER_LINK/getsignal$CURRMODEM
		$ROOTER_LINK/getsignal$CURRMODEM $CURRMODEM $PROT &
		ln -s $ROOTER/connect/conmon.sh $ROOTER_LINK/con_monitor$CURRMODEM
		$ROOTER_LINK/con_monitor$CURRMODEM $CURRMODEM &
		if [ $SP -gt 0 ]; then
			if [ -e $ROOTER/connect/postconnect.sh ]; then
				$ROOTER/connect/postconnect.sh $CURRMODEM
			fi
			if [ -e $ROOTER/timezone.sh ]; then
				TZ=$(uci -q get modem.modeminfo$CURRMODEM.tzone)
				if [ "$TZ" = "1" ]; then
					log "Set TimeZone"
					$ROOTER/timezone.sh &
				fi
			fi
		fi
		# IPv6-only detection for the preserved data session. The modem owns
		# the PDP context here, so this stays read-only: no AT+CGPIAF write.
		# Classify every address field as a whole; a blind cut -f2 concatenates
		# fields and can look like an IPv4-only PDP.
		PC4=""
		PC6=""
		log "Checking preserved PDP addresses for CLAT decision"
		if [ -n "$CPORT" ]; then
			if ! at_read "AT+CGPADDR"; then
				log "Preserved PDP address read unavailable (AT busy) - leaving to watchdog"
				exit 0
			fi
			OX=$(echo "$OX" | grep "^+CGPADDR: $CID,")
			for ADDR in $(echo "$OX" | cut -d, -f2- | tr -d '"' | tr ',' ' '); do
				KIND=$(classify_pdp_token "$ADDR")
				case "$KIND" in
					4:*) [ -n "$PC4" ] || PC4="${KIND#4:}" ;;
					6:*) [ -n "$PC6" ] || PC6="${KIND#6:}" ;;
				esac
			done
			log "Preserved PDP address(es): $PC4 $PC6"

			# Some modems do not answer CGPADDR for the active CID. Fall back
			# to the read-only 3GPP CGCONTRDP query before deciding. A skipped
			# read is not an empty PDP: it ends the connect instead of deciding
			# a CLAT action from unknown data.
			if [ -z "$PC4" ] && [ -z "$PC6" ]; then
				if ! at_read "AT+CGCONTRDP=$CID"; then
					log "Preserved PDP address read unavailable (AT busy) - leaving to watchdog"
					exit 0
				fi
				CX="$OX"
				CX=$(echo "$CX" | grep "^+CGCONTRDP: $CID,")
				for ADDR in $(echo "$CX" | cut -d, -f3 | tr -d '"' | tr '/+^;' '    '); do
					KIND=$(classify_pdp_token "$ADDR")
					case "$KIND" in
						4:*) [ -n "$PC4" ] || PC4="${KIND#4:}" ;;
						6:*) [ -n "$PC6" ] || PC6="${KIND#6:}" ;;
					esac
				done
				log "Preserved PDP address(es) via CGCONTRDP: $PC4 $PC6"
			fi
			# 0.0.0.0 and the all-zero IPv6 are "no address", not addresses.
			# Left as text they count as a usable IPv4 and retire the CLAT on
			# an IPv6-only PDP, which leaves IPv4 dark (#21).
			[ "$PC4" = "0.0.0.0" ] && PC4=""
			case "$PC6" in
				""|0000:0000:0000:0000:0000:0000:0000:0000|0:0:0:0:0:0:0:0) PC6="" ;;
			esac
		fi
		# A valid IPv4 means dual-stack or IPv4-only and always retires CLAT,
		# with or without IPv6. Only a global-unicast IPv6 with no IPv4 gets a
		# CLAT (QMI/MBIM v6cap=1). Nothing parsed -> leave state unchanged:
		# a malformed reply must not take IPv4 dark on an IPv6-only SIM.
		CLAT_ACTION=retire
		if [ -z "$PC4" -a -z "$PC6" ]; then
			log "Preserved PDP addresses unparseable; leaving CLAT state unchanged"
			CLAT_ACTION=leave
		elif [ -n "$PC6" ] && [ -z "$PC4" ]; then
			case "$PC6" in
				[23]*) CLAT_ACTION=add ;;
				*) log "Preserved IPv6 is not global unicast; no CLAT" ;;
			esac
		fi
		log "Preserved PDP CLAT decision: $CLAT_ACTION (ipv4='$PC4' ipv6='$PC6')"
		if [ "$CLAT_ACTION" = "add" ]; then
			if ! addclat; then
				log "Preserved IPv6-only PDP: CLAT did not come up - restarting"
				echo 'MONSTAT="DOWN (no CLAT)"' > /tmp/monstat$CURRMODEM
				uci set modem.modem$CURRMODEM.connected=0
				uci commit modem
				( sleep 10; $ROOTER/luci/restart.sh $CURRMODEM 11 ) &
				exit 0
			fi
			if ! $ROOTER/connect/datacheck.sh $CURRMODEM --any --tries 3 --timeout 3 --quiet; then
				log "Preserved IPv6-only PDP: no data path after CLAT - restarting"
				echo 'MONSTAT="DOWN (no data path)"' > /tmp/monstat$CURRMODEM
				uci set modem.modem$CURRMODEM.connected=0
				uci commit modem
				( sleep 10; $ROOTER/luci/restart.sh $CURRMODEM 11 ) &
				exit 0
			fi
		elif [ "$CLAT_ACTION" = "retire" ]; then
			# Never leave a CLAT up unless this is a global-v6-only PDP.
			log "Retiring CLAT$INTER (usable IPv4 present in PDP)"
			$ROOTER/connect/retire_clat.sh "$INTER"
		fi
		# Publish connected only once the PDP/CLAT decision above is settled:
		# chkconn1 stops counting at connected=1 and must not do so early.
		uci set modem.modem$CURRMODEM.connected=1
		uci commit modem
		if [ -e $ROOTER/modem-led.sh ]; then
			$ROOTER/modem-led.sh $CURRMODEM 3
		fi
		log "Preserved connection setup complete"
		log "Hostless connect script - Normal Exit"
		exit 0
	fi
fi

hostless=$(uci -q get modem.modeminfo$CURRMODEM.hostless)
$ROOTER/connect/handlettl.sh $CURRMODEM "$hostless" &

if [ -e $ROOTER/connect/quic_bypass.sh ]; then
	$ROOTER/connect/quic_bypass.sh $CURRMODEM
fi

mode=$(uci -q get profile.disable.mode)
if [ -z "$mode" ]; then
	autoapn=$(uci -q get profile.disable.autoapn)
else
	if [ "$mode" = "0" ]; then
		autoapn="1"
	else
		autoapn=""
	fi
fi
imsi=$(uci -q get modem.modem$CURRMODEM.imsi)
mcc6=${imsi:0:6}
mcc5=${imsi:0:5}
get_connect
apndata=""
if [ -e /usr/lib/rooter/connect/apndata.sh ]; then
	/usr/lib/rooter/connect/apndata.sh $CURRMODEM
	if [ -e /tmp/apndata ]; then
		apndata=$(cat /tmp/apndata)" "
	fi
fi

apd=0
if [ -e /usr/lib/autoapn/apn.data ]; then
	apd=1
fi
pdptype="ipv4v6"
IPVAR=$(uci -q get modem.modeminfo$CURRMODEM.pdptype)
case "$IPVAR" in
	"IP" )
		pdptype="ipv4"
	;;
	"IPV6" )
		pdptype="ipv6"
	;;
	"IPV4V6" )
		pdptype="ipv4v6"
	;;
esac
if [ "$autoapn" = "1" -a $apd -eq 1 ]; then
	log "Use AutoAPN"
	isplist=$(grep -F "$mcc6" '/usr/lib/autoapn/apn.data')
	if [ -z "$isplist" ]; then
		isplist=$(grep -F "$mcc5" '/usr/lib/autoapn/apn.data')
		if [ -z "$isplist" ]; then
			isplist="000000,$NAPN,Default,$NPASS,$CID,$NUSER,$NAUTH,$pdptype"
			if [ ! -z "$NAPN2" ]; then
				isplist=$isplist" 000000,$NAPN2,Default,$NPASS,$CID,$NUSER,$NAUTH,$pdptype"
			fi
			if [ ! -z "$NAPN3" ]; then
				isplist=$isplist" 000000,$NAPN3,Default,$NPASS,$CID,$NUSER,$NAUTH,$pdptype"
			fi
		fi
	fi
else
	if [ -z "$apndata" ]; then
		log "Use Profile Data"
		isplist=$apndata"000000,$NAPN,Default,$NPASS,$CID,$NUSER,$NAUTH,$pdptype"
		if [ ! -z "$NAPN2" ]; then
			isplist=$isplist" 000000,$NAPN2,Default,$NPASS,$CID,$NUSER,$NAUTH,$pdptype"
		fi
		if [ ! -z "$NAPN3" ]; then
			isplist=$isplist" 000000,$NAPN3,Default,$NPASS,$CID,$NUSER,$NAUTH,$pdptype"
		fi
	else
		log "Use APN Database"
		isplist=$apndata
	fi
fi
log "$isplist"
uci set modem.modeminfo$CURRMODEM.isplist="$isplist"
uci commit modem
rm -f /tmp/usbwait
for isp in $isplist
do
	NAPN=$(echo $isp | cut -d, -f2)
	NPASS=$(echo $isp | cut -d, -f4)
	CID=$(echo $isp | cut -d, -f5)
	NUSER=$(echo $isp | cut -d, -f6)
	NAUTH=$(echo $isp | cut -d, -f7)
	if [ "$NPASS" = "nil" ]; then
		NPASS="NIL"
	fi
	if [ "$NUSER" = "nil" ]; then
		NUSER="NIL"
	fi
	if [ "$NAUTH" = "nil" ]; then
		NAUTH="0"
	fi
	export SETAPN=$NAPN
	export SETUSER=$NUSER
	export SETPASS=$NPASS
	export SETAUTH=$NAUTH
	export PINCODE=$PINC

	uci set modem.modem$CURRMODEM.apn=$NAPN
	uci set modem.modem$CURRMODEM.user=$NUSER
	uci set modem.modem$CURRMODEM.passw=$NPASS
	uci set modem.modem$CURRMODEM.auth=$NAUTH
	uci set modem.modem$CURRMODEM.pin=$PINC
	uci commit modem
	
log "$SP"
	
	if [ $SP -eq 2 ]; then
		get_connect
		export SETAPN=$NAPN
		BRK=1

		while [ $BRK -eq 1 ]; do
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "connect-zecm.gcom" "$CURRMODEM")
			chcklog "$OX"
			ERROR="ERROR"
			if `echo ${OX} | grep "${ERROR}" 1>/dev/null 2>&1`
			then
				$ROOTER/signal/status.sh $CURRMODEM "$MAN $MOD" "Failed to Connect : Retrying"
			else
				BRK=0
			fi
		done
	fi

	if [ $SP -eq 4 ]; then
		#get_connect
		export SETAPN=$NAPN
		BRK=1

		while [ $BRK -eq 1 ]; do
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "connect-fecm.gcom" "$CURRMODEM")
			chcklog "$OX"
			log " "
			log "Fibocom Connect : $OX"
			log " "
			ERROR="ERROR"
			if `echo ${OX} | grep "${ERROR}" 1>/dev/null 2>&1`
			then
				$ROOTER/signal/status.sh $CURRMODEM "$MAN $MOD" "Failed to Connect : Retrying"
			else
				BRK=0
				get_ip
				if [ "$AT_READ_FAILED" = "1" ]; then
					log "PDP address read unavailable (AT busy) - leaving to watchdog"
					exit 0
				fi
			fi
		done
	fi
		
	if [ $SP = 8 -o  $SP = 9 ]; then
		log "FM350 Connection Command"
		uci commit modem
		log "Setting Up Connection Data using $NAPN"
		BRK=0
		IPVAR="IP"
		ATCMDD="AT+CREG=0;+CGREG=0;+CEREG=0;+C5GREG=3;+CGEREP=2,1"
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		ATCMDD="AT+CGPIAF=1,0,0,0"
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		ATCMDD="AT+COPS=2;+COPS=3,0"
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		ATCMDD="AT+CGDCONT=0,\"$IPVAR\",\"$NAPN\""
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		ATCMDD="AT+EIAAPN=\"$NAPN\",0,\"$IPVAR\",\"$IPVAR\",$NAUTH,\"$NUSER\",\"$NPASS\""
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		ATCMDD="AT+CGDCONT=1,\"$IPVAR\",\"$NAPN\""
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		sleep 3
		log "Checking Registration"
		ATCMDD="AT+COPS=0"
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		while [ true ]; do
			ATCMDD="AT+CEREG?"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
			cgev=$(echo "$OX" | grep -o "+CEREG: [0-9],[0-9]" )
			cgev=$(echo "$cgev" | cut -d, -f2 )
			if [ "$cgev" = "1" ]; then
				log "Registered"
				break;
			fi
			log "Registering"
			let cntr=$cntr+1
			if [ "$cntr" -gt 2 ]; then
				BRK=1
				break
			fi
			sleep 5
		done
		if [ "${BRK:-0}" -eq 1 ]; then
			log "Failed to Register"
		else
			log "Attach to packet domain"
			ATCMDD="AT+CGATT=1"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
			ERROR="ERROR"
			if `echo ${OX} | grep "${ERROR}" 1>/dev/null 2>&1`
			then
				log "Failed to attach to packet domain"
			else
				log "Activate PDP context"
				cntr=0
				while [ true ]; do
					ATCMDD="AT+CGACT=1,1"
					OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
					cgev=$(echo "$OX" | grep "+CGEV")
					if [ ! -z "$cgev" ]; then
						break;
					fi
					log "Activating"
					let cntr=$cntr+1
					if [ "$cntr" -gt 2 ]; then
						BRK=1
						break
					fi
					sleep 5
				done	
				if [ "$BRK" -eq 1 ]; then
					log "Failed to activate PDP context with $NAPN"
				else
					log "PDP context activated"
					ATCMDD="AT+CGPADDR=1"
					OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
					log "$OX"
					URCvalue=$(echo $OX | sed -e 's/"//g')
					IPaddress1=$(echo $URCvalue | awk -F ',' '{print $2}')
					IPaddress2=$(echo $URCvalue | awk -F ',' '{print $3}')
					if [ -z "$IPaddress1" ]; then
						BRK=1
						log "No IP Address"
					else
						if [ $(IPversion $IPaddress1) = 'IPv4' ]; then
							v4address=$IPaddress1
							v4netmask=$(subnet_calc $v4address)
							v4gateway=$(echo $v4netmask | awk -F ' ' '{print $2}')
							v4netmask=$(echo $v4netmask | awk -F ' ' '{print $1}')
							log "IPv4 address : $v4address"
							log "IPv4 gateway : $v4gateway"
							ATCMDD="AT+CGCONTRDP=1"
							OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
							URCvalue=$(echo $OX | sed -e 's/"//g')
							dns1=$(echo $URCvalue | awk -F ',' '{print $6}')
							# +CGCONTRDP field 4 is "<addr>.<mask>" (TS 27.007
							# 10.1.24) or "<addr>/<prefix>" on some vendors.
							# Keep /24 when the modem does not report a usable mask.
							v4mask=""
							v4addr_mask=$(echo $URCvalue | awk -F ',' '{print $4}')
							case "$v4addr_mask" in
							*/*)
								v4mask=$(prefix_to_mask "${v4addr_mask##*/}")
								case "${v4addr_mask%%/*}" in
								*[!0-9.]*|'') v4mask="" ;;
								esac
								;;
							*.*.*.*.*)
								v4mask=$(echo "$v4addr_mask" | cut -d. -f5-8)
								;;
							esac
							if [ -n "$v4mask" ]; then
								echo "$v4mask" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || v4mask=""
							fi
							[ -z "$v4mask" ] && v4mask="255.255.255.0"
							log "IPv4 netmask : $v4mask"
							log "DNS : $dns1"
							uci set network.wan$INTER.proto='static'
							uci set network.wan$INTER.ipaddr="$v4address"
							uci set network.wan$INTER.netmask="$v4mask"
							uci set network.wan$INTER.gateway="$v4gateway"
							uci set network.wan$INTER.dns="$dns1"
							uci set network.wan$INTER.peerdns=0
							set_dns
							uci commit network
							ifup wan$INTER
						else
							BRK=1
							log "No IPV4 Address"
						fi
					fi
				fi
			fi
		fi
		rm -f /tmp/usbwait
	fi

	if [ $SP = 5 ]; then
		#get_connect
		if [ -n "$NAPN" ]; then
			$ROOTER/common/lockchk.sh $CURRMODEM
			if [ $idP = 6026 ]; then
				IPN=1
				case "$PDPT" in
				"IPV6" )
					IPN=2
					;;
				"IPV4V6" )
					IPN=3
					;;
				esac
				ATCMDD="AT+QICSGP=$CID,$IPN,\"$NAPN\""
				OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
				ATCMDD="AT+QNETDEVCTL=2,$CID,1"
				OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
			else
				check_apn
				log "Using $NAPN"
			fi
		fi
		ATCMDD="AT+CNMI?"
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		if `echo $OX | grep -o "+CNMI: [0-3],2," >/dev/null 2>&1`; then
			ATCMDD="AT+CNMI=0,0,0,0,0"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		fi
		ATCMDD="AT+QINDCFG=\"smsincoming\""
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		if `echo $OX | grep -o ",1" >/dev/null 2>&1`; then
			ATCMDD="AT+QINDCFG=\"smsincoming\",0,1"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		fi
		ATCMDD="AT+QINDCFG=\"all\""
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		if `echo $OX | grep -o ",1" >/dev/null 2>&1`; then
			ATCMDD="AT+QINDCFG=\"all\",0,1"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		fi
		log "Quectel Unsolicited Responses Disabled"
		$ROOTER/luci/celltype.sh $CURRMODEM
		ATCMDD="AT+QINDCFG=\"all\",1"
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		BRK=0
		get_ip
		if [ "$AT_READ_FAILED" = "1" ]; then
			log "PDP address read unavailable (AT busy) - leaving to watchdog"
			exit 0
		fi
		# AT+QMAP is only useful when IPv4 is expected but CGPADDR omitted or
		# zeroed it; on an IPv6-only profile there is no v4 to find.
		if [ -z "$ip4" ]; then
			case "$IPVAR" in
			IP|IPV4V6)
				if at_read "AT+QMAP=\"WWAN\""; then
					echo "$OX" > /tmp/wwanox
					while IFS= read -r line; do
						qm=$(echo "$line" | grep "IPV4")
						if [ ! -z "$qm" ]; then
							ip4=$(echo $line | cut -d, -f5 | tr -d '"' )
						fi
						qm=$(echo "$line" | grep "IPV6")
						if [ ! -z "$qm" ]; then
							ip6=$(echo $line | cut -d, -f5 | tr -d '"' )
						fi
					done < /tmp/wwanox
					rm -f /tmp/wwanox
					[ "$ip4" = "0.0.0.0" ] && ip4=""
					case "$ip6" in
						""|0000:0000:0000:0000:0000:0000:0000:0000|0:0:0:0:0:0:0:0) ip6="" ;;
					esac
					log "WWAN IP : $ip4 $ip6"
				else
					log "PDP address read unavailable (AT busy) - leaving to watchdog"
					exit 0
				fi
				;;
			esac
		fi
		if [ -z "$ip4" -a -z "$ip6" ]; then
			BRK=1
			log "No IP Address"
		fi
		if [ "$BRK" = 0 ]; then
			if [ -n "$ip6" ]; then
				check_ip
				if [ "$v6cap" -gt 0 ]; then
					ip6=$ip6
					addv6
				fi
			fi
		fi
	fi

	if [ $SP -eq 6 ]; then
		#get_connect
		export SETAPN=$NAPN
		BRK=1

		while [ $BRK -eq 1 ]; do
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "connect-ncm.gcom" "$CURRMODEM")
			chcklog "$OX"
			ERROR="ERROR"
			if `echo ${OX} | grep "${ERROR}" 1>/dev/null 2>&1`
			then
				$ROOTER/signal/status.sh $CURRMODEM "$MAN $MOD" "Failed to Connect : Retrying"
			else
				BRK=0
			fi
		done
	fi

	if [ $SP -eq 7 ]; then
		#get_connect
		export SETAPN=$NAPN
		BRK=1

		if [ -n "$NAPN" ]; then
			check_apn
		fi

		while [ $BRK -eq 1 ]; do
			ATCMDD="AT\$ECMCALL=1"
			OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
			chcklog "$OX"
			ERROR="ERROR"
			if `echo ${OX} | grep "${ERROR}" 1>/dev/null 2>&1`
			then
				$ROOTER/signal/status.sh $CURRMODEM "$MAN $MOD" "Failed to Connect : Retrying"
			else
				BRK=0
				get_ip
				if [ "$AT_READ_FAILED" = "1" ]; then
					log "PDP address read unavailable (AT busy) - leaving to watchdog"
					exit 0
				fi
				if [ -n "$ip6" ]; then
					check_ip
					if [ "$v6cap" -gt 0 ]; then
						BRK=0
						#addv6
					fi
				fi
			fi
		done
	fi

	if [ $BRK = 0 ]; then
		break
	fi
done

if [ $BRK = 1 ]; then
	log "Did not connect"
	if [ $SP = 8 -o  $SP = 9 ]; then
		/usr/lib/rooter/luci/restart.sh $CURRMODEM 11 1
	fi
	exit 0
fi

rm -f /tmp/usbwait

ifup wan$INTER
# Same bounded wait as addclat(). Wait for a positive "up": true, because
# waiting for the absence of "down"/"pending" has no failure exit when the
# modem's DHCP server never answers, and treats an unreadable ifstatus as up.
wcnt=0
while ! ifstatus wan$INTER 2>/dev/null | grep -q '"up": true'; do
	wcnt=$((wcnt+1))
	if [ "$wcnt" -ge 60 ]; then
		log "wan$INTER did not come up after 60s - no DHCP lease on ${ifname:-wan$INTER}"
		uci set modem.modem$CURRMODEM.connected=0
		uci commit modem
		exit 0
	fi
	sleep 1
done
wan_ip=$(expr "`ifstatus wan$INTER | grep '"nexthop":'`" : '.*"nexthop": "\(.*\)"')
if [ $? -ne 0 ] ; then
	wan_ip=192.168.0.1
fi
uci set modem.modem$CURRMODEM.ip=$wan_ip
uci commit modem

PROT=5

if [ $SP -gt 1 ]; then
	ln -s $ROOTER/signal/modemsignal.sh $ROOTER_LINK/getsignal$CURRMODEM
	$ROOTER_LINK/getsignal$CURRMODEM $CURRMODEM $PROT &
else
	VENDOR=$(uci -q get modem.modem$CURRMODEM.idV)
	case $VENDOR in
	"19d2" )
		TIMEOUT=3
		wget -O /tmp/connect.file http://$wan_ip/goform/goform_set_cmd_process?goformId=CONNECT_NETWORK &
		handle_timeout "$!"
		ln -s $ROOTER/signal/ztehostless.sh $ROOTER_LINK/getsignal$CURRMODEM
		$ROOTER_LINK/getsignal$CURRMODEM $CURRMODEM $PROT &
		;;
	"12d1" )
		log "Huawei Hostless"
		ln -s $ROOTER/signal/huaweihostless.sh $ROOTER_LINK/getsignal$CURRMODEM
		$ROOTER_LINK/getsignal$CURRMODEM $CURRMODEM $PROT &
		;;
	* )
		log "Other Hostless"
		ln -s $ROOTER/signal/otherhostless.sh $ROOTER_LINK/getsignal$CURRMODEM
		$ROOTER_LINK/getsignal$CURRMODEM $CURRMODEM $PROT &
		;;
esac
fi

ln -s $ROOTER/connect/conmon.sh $ROOTER_LINK/con_monitor$CURRMODEM
$ROOTER_LINK/con_monitor$CURRMODEM $CURRMODEM &

if [ $SP -gt 0 ]; then
	if [ -e $ROOTER/connect/postconnect.sh ]; then
		$ROOTER/connect/postconnect.sh $CURRMODEM
	fi
	ATCMDD=$(uci -q get modem.modeminfo$CURRMODEM.atc)
	if [ -n "$ATCMDD" ]; then
		OX=$($ROOTER/gcom/gcom-locked "/dev/ttyUSB$CPORT" "run-at.gcom" "$CURRMODEM" "$ATCMDD")
		OX=$($ROOTER/common/processat.sh "$OX")
		ERROR="ERROR"
		if `echo $OX | grep "$ERROR" 1>/dev/null 2>&1`
		then
			log "Error sending custom AT command: $ATCMDD with result: $OX"
		else
			log "Sent custom AT command: $ATCMDD with result: $OX"
		fi
	fi

	if [ -e $ROOTER/timezone.sh ]; then
		TZ=$(uci -q get modem.modeminfo$CURRMODEM.tzone)
		if [ "$TZ" = "1" ]; then
			log "Set TimeZone"
			$ROOTER/timezone.sh &
		fi
	fi
fi

#CLB=$(uci -q get modem.modeminfo$CURRMODEM.lb)
CLB=1
if [ -e /etc/config/mwan3 ]; then
	ENB=$(uci -q get mwan3.wan$INTER.enabled)
	if [ ! -z "$ENB" ]; then
		if [ "$CLB" = "1" ]; then
			uci set mwan3.wan$INTER.enabled=1
		else
			uci set mwan3.wan$INTER.enabled=0
		fi
		uci commit mwan3
		/usr/sbin/mwan3 restart
	fi
fi

# IPv6-only ECM (normal path): get_ip()/check_ip() already parsed the modem's
# PDP addresses, so only add CLAT when v6 is present and there is no real v4
# PDP. wan${INTER}_6 must exist; addclat() relies on its host dependency.
if [ -z "$ip4" -a -n "$ip6" ] && uci -q get network.wan${INTER}_6 >/dev/null 2>&1; then
	if ! addclat; then
		log "IPv6-only PDP: CLAT did not come up - restarting"
		echo 'MONSTAT="DOWN (no CLAT)"' > /tmp/monstat$CURRMODEM
		uci set modem.modem$CURRMODEM.connected=0
		uci commit modem
		( sleep 10; $ROOTER/luci/restart.sh $CURRMODEM 11 ) &
		exit 0
	fi
	if ! $ROOTER/connect/datacheck.sh $CURRMODEM --any --tries 3 --timeout 3 --quiet; then
		log "IPv6-only PDP: no data path after CLAT - restarting"
		echo 'MONSTAT="DOWN (no data path)"' > /tmp/monstat$CURRMODEM
		uci set modem.modem$CURRMODEM.connected=0
		uci commit modem
		( sleep 10; $ROOTER/luci/restart.sh $CURRMODEM 11 ) &
		exit 0
	fi
else
	if [ -e /etc/config/mwan3 ]; then
		uci set mwan3.wan$INTER.enabled=1
		uci set mwan3.wan${INTER}_6.enabled=1
		uci set mwan3.CLAT$INTER.enabled=0
		uci commit mwan3
		/usr/sbin/mwan3 restart
	fi
fi

# Publish the connected state only after the CLAT/data-path decision above has
# succeeded. chkconn1 stops counting the moment connected=1 appears, so setting
# it earlier made the watchdog log 'Normal Exit' before the data path existed.
uci set modem.modem$CURRMODEM.connected=1
uci commit modem
if [ -e $ROOTER/modem-led.sh ]; then
	$ROOTER/modem-led.sh $CURRMODEM 3
fi
$ROOTER/log/logger "HostlessModem #$CURRMODEM Connected with IP $wan_ip"

log "Hostless connect script - Normal Exit"
