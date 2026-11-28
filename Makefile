#
# Copyright (C) 2026 Marco Manenti <marco.manenti@gmail.com>
#
# This is free software, licensed under the Apache License, Version 2.0 .
#

include $(TOPDIR)/rules.mk

LUCI_TITLE:=WireGuard road-warrior configurator
LUCI_DESCRIPTION:=Set up a WireGuard server, firewall and clients with QR codes in a few clicks
LUCI_DEPENDS:=+luci-base +luci-proto-wireguard +wireguard-tools +kmod-wireguard +rpcd-mod-ucode +luci-lib-uqr
LUCI_PKGARCH:=all

PKG_LICENSE:=Apache-2.0
PKG_MAINTAINER:=Marco Manenti <marco.manenti@gmail.com>

define Package/luci-app-wgpeer/conffiles
/etc/config/wgpeer
endef

include ../../luci.mk

# call BuildPackage - OpenWrt buildroot signature
