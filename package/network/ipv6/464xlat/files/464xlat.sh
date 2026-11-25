#!/bin/sh
# 464xlat.sh - 464xlat CLAT
#
# Copyright (c) 2015 Steven Barth <cyrus@openwrt.org>
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License version 2
# as published by the Free Software Foundation
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

[ -n "$INCLUDE_ONLY" ] || {
	. /lib/functions.sh
	. /lib/functions/network.sh
	. ../netifd-proto.sh
	init_proto "$@"
}

proto_464xlat_setup() {
	local cfg="$1"
	local iface="$2"
	local link="464-$cfg"

	local ip6addr ip6prefix tunlink zone inter u48
	json_get_vars ip6addr ip6prefix tunlink zone

	[ "$zone" = "-" ] && zone=""

	# ROOter CLAT<n> is created with add_dynamic(), which does not inherit
	# netifd's ula_prefix-derived anycast. Derive one per modem here:
	# <ula_prefix /48>:<modem>::1. It stays in ULA space so nat46 translates
	# it, and the modem number keeps multiple CLATs distinct. The netifd
	# auto-CLAT (wanN_6_4) is untouched because its name is not CLAT<n>.
	if [ -z "$ip6addr" ] && [ "${cfg#CLAT}" != "$cfg" ]; then
		inter=${cfg#CLAT}
		case "$inter" in
			''|*[!0-9]*) ;;
			*)
				u48=$(uci -q get network.globals.ula_prefix)
				u48=${u48%%/*}
				u48=${u48%::}
				[ -n "$u48" ] && ip6addr="$u48:$inter::1"
				;;
		esac
	fi

	# ROOter CLAT<n> can learn the NAT64 prefix directly from the carrier
	# resolver. Passing it to 464xlatcfg removes CLAT's dependency on
	# dnsmasq's DNS64 behaviour: mwan3 failover keeps only the public Quad9
	# forwarders, which do not answer ipv4only.arpa with a DNS64 AAAA. Query
	# the IPv6 resolvers of the tunlink with default source selection, so this
	# also needs the plain v6 default from 99-pd-default.sh on source-locked
	# links (MBIM). A failed lookup leaves ip6prefix empty and 464xlatcfg
	# falls back to its own ipv4only.arpa resolution.
	if [ -z "$ip6prefix" ] && [ "${cfg#CLAT}" != "$cfg" ]; then
		local clat_dns clat_server clat_reply clat_aaaa n inter
		inter=${cfg#CLAT}
		network_get_dnsserver clat_dns "$tunlink"
		# Some protocols (or peerdns=0) leave tunlink without DNS; fall back to
		# the carrier resolvers the proto script saved for this modem.
		[ -z "$clat_dns" ] && clat_dns=$(cat /tmp/v6dns$inter 2>/dev/null)
		for clat_server in $clat_dns; do
			case "$clat_server" in
				*:*) ;;
				*) continue ;;
			esac
			n=0
			while [ $n -lt 3 ]; do
				clat_reply=$(nslookup -type=aaaa -timeout=5 ipv4only.arpa "$clat_server" 2>/dev/null)
				# Busybox nslookup prints "Address:" or "Address 1:"; take the
				# last field and keep only IPv6 answers that are not the server.
				clat_aaaa=$(echo "$clat_reply" | awk '/Address/ { print $NF }' \
					| grep -E '^[0-9a-fA-F:]+$' | grep -v ':53$' \
					| grep -v -F "$clat_server" | tail -n1)
				[ -n "$clat_aaaa" ] && break
				n=$((n + 1))
			done
			[ -n "$clat_aaaa" ] && break
		done
		if [ -n "$clat_aaaa" ]; then
			ip6prefix="$clat_aaaa"
			logger -t 464xlat "CLAT$inter: derived NAT64 prefix $clat_aaaa from $clat_server"
		else
			logger -t 464xlat "CLAT$inter: NAT64 prefix derivation failed"
		fi
	fi

	( proto_add_host_dependency "$cfg" "::" "$tunlink" )

	if [ -z "$tunlink" ] && ! network_find_wan6 tunlink; then
		proto_notify_error "$cfg" "NO_WAN_LINK"
		return
	fi
	network_get_device tundev "$tunlink"

	ip6addr=$(464xlatcfg "$link" "$tundev" "$ip6prefix" 192.0.0.1 $ip6addr)
	if [ -z "$ip6addr" ]; then
		proto_notify_error "$cfg" "CLAT_CONFIG_FAILED"
		return
	fi

	ip -6 rule del from all lookup local
	ip -6 rule add from all lookup local pref 1
	ip -6 rule add to $ip6addr lookup prelocal pref 0
	ip -6 rule add from $ip6addr lookup main pref 100
	echo "$ip6addr" > /tmp/464-$cfg-anycast

	proto_init_update "$link" 1
	# mwan3 resolves a per-interface IPv4 source for trackers. 192.0.0.1
	# is the CLAT v4 address / SNAT target, so register it with netifd here.
	proto_add_ipv4_address "192.0.0.1" "32"
	proto_add_ipv4_route "0.0.0.0" 0 "" "" 5
	proto_add_ipv6_route $ip6addr 128 "" "" "" "" 128

	proto_add_data
	[ -n "$zone" ] && json_add_string zone "$zone"

	json_add_array firewall
		[ -z "$zone" ] && zone=$(fw3 -q network $iface 2>/dev/null)

		json_add_object ""
			json_add_string type nat
			json_add_string target SNAT
			json_add_string family inet
			json_add_string snat_ip 192.0.0.1
		json_close_object
		[ -n "$zone" ] && {
			json_add_object ""
				json_add_string type rule
				json_add_string family inet6
				json_add_string proto all
				json_add_string direction in
				json_add_string dest "$zone"
				json_add_string src "$zone"
				json_add_string src_ip $ip6addr
				json_add_string target ACCEPT
			json_close_object
		}
	json_close_array
	proto_close_data

	proto_send_update "$cfg"
}

proto_464xlat_teardown() {
	local cfg="$1"
	local link="464-$cfg"

	[ -f /tmp/464-$cfg-anycast ] || return
	local ip6addr=$(cat /tmp/464-$cfg-anycast)

	464xlatcfg "$link"

	rm -rf /tmp/464-$cfg-anycast
	[ -n "$ip6addr" ] && ip -6 rule del to $ip6addr lookup prelocal
	[ -n "$ip6addr" ] && ip -6 rule del from $ip6addr lookup main pref 100

	if [ -z "$(ls /tmp/464-*-anycast 2>&-)" ]; then
		ip -6 rule del from all lookup local
		ip -6 rule add from all lookup local pref 0
	fi

	# Kill conntracks SNATed to 192.0.0.1
	echo 192.0.0.1 > /proc/net/nf_conntrack
}

proto_464xlat_init_config() {
	no_device=1
	available=1

	proto_config_add_string "ip6prefix"
	proto_config_add_string "ip6addr"
	proto_config_add_string "tunlink"
	proto_config_add_string "zone"
}

[ -n "$INCLUDE_ONLY" ] || {
        add_protocol 464xlat
}
