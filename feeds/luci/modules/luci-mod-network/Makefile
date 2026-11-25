#
# Copyright (C) 2008-2014 The LuCI Team <luci@lists.subsignal.org>
#
# This is free software, licensed under the Apache License, Version 2.0 .
#

include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI Network Administration
LUCI_DEPENDS:=+luci-base +rpcd-mod-iwinfo +luci-lib-uqr

PKG_LICENSE:=Apache-2.0

# Local fix: the DNS forwardings description now recommends public DNS when
# mwan3 does loadbalancing/failover. luci.mk derives PKG_VERSION from git, so
# bump PKG_RELEASE (default 1) to give the rebuilt ipk a distinct version and
# force a reinstall over the stock file.
PKG_RELEASE:=2

include ../../luci.mk

# call BuildPackage - OpenWrt buildroot signature

