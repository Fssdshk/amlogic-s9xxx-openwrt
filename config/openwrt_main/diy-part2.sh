#!/bin/bash
#========================================================================================================================
# OES Plus · 官方主干云编译 diy-part2.sh（v2 · 不编 OpenClash 本体版）
# 替换位置：你的 fork 里 config/openwrt_main/diy-part2.sh
# 执行时机：feeds update + install 之后、make defconfig 之前，由 workflow 以 "<IP> <CCACHE>" 两个参数调用
#
# 本版设计原则（对应需求）：
#   1. 系统本体只用官方源码编译，不给任何第三方 feed / ipk / apk
#   2. OpenClash 与 Surfshark 配置一律刷完再装，不进固件、不预置、不上传
#   3. 内核态模块（kmod-*）必须随固件编入 —— 因为运行内核 6.18.65 与官方源 kmod 版本易错配
#   4. 用户态包（ruby、curl、dnsmasq-full 等）交给刷后 apk 官方源，固件保持精简
#   5. 保住 A/B 升级能力：btrfs 支持 + btrfs-progs + luci-app-amlogic 三项缺一不可
#========================================================================================================================

# ============================== 开关 ==============================
WITH_OPENCLASH="false"   # 保持 false：OpenClash 本体刷后用官方 apk 装
PRELOAD_MIHOMO="false"   # 保持 false：mihomo 核心刷后放 /etc/openclash/core
# ==================================================================

# ------------------------------- Main source configuration -------------------------------
#
# 设置默认 LAN IP（workflow 的 openwrt_ip 参数经 $1 传入）
default_ip="192.168.1.1"
ip_regex="^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$"
[[ -n "${1}" && "${1}" != "${default_ip}" && "${1}" =~ ${ip_regex} ]] && {
    echo "Modify default IP address to: ${1}"
    sed -i "/lan) ipad=\${ipaddr:-/s/\${ipaddr:-\"[^\"]*\"}/\${ipaddr:-\"${1}\"}/" package/base-files/*/bin/config_generate
}

# 设置 root 默认密码（官方逻辑：空密码改为 password；首启后必须立刻改）
sed -i 's/root:::0:99999:7:::/root:$1$V4UetPzk$CYXluq4wUazHjmCDBCqXF.::0:99999:7:::/g' package/base-files/files/etc/shadow

# 写入构建来源信息
sed -i "s|DISTRIB_REVISION='.*'|DISTRIB_REVISION='R$(date +%Y.%m.%d)'|g" package/base-files/files/etc/openwrt_release
echo "DISTRIB_SOURCEREPO='github.com/openwrt/openwrt'" >>package/base-files/files/etc/openwrt_release
echo "DISTRIB_SOURCECODE='openwrt'" >>package/base-files/files/etc/openwrt_release
echo "DISTRIB_SOURCEBRANCH='main'" >>package/base-files/files/etc/openwrt_release

# ccache 配置
sed -i '/CONFIG_DEVEL/d' .config
sed -i '/CONFIG_CCACHE/d' .config
if [[ "${2}" == "true" ]]; then
    echo "CONFIG_DEVEL=y" >>.config
    echo "CONFIG_CCACHE=y" >>.config
    echo 'CONFIG_CCACHE_DIR="$(TOPDIR)/.ccache"' >>.config
else
    echo '# CONFIG_DEVEL is not set' >>.config
    echo "# CONFIG_CCACHE is not set" >>.config
    echo 'CONFIG_CCACHE_DIR=""' >>.config
fi
#
# ------------------------------- Main source configuration ends -------------------------------

# ------------------------------- 本项目追加段 -------------------------------

# 幂等追加/删除 .config 选项
add_pkg() {
    local key="CONFIG_PACKAGE_$1"
    sed -i "/^${key}=/d" .config
    sed -i "/^# ${key} is not set/d" .config
    echo "${key}=y" >>.config
}
del_pkg() {
    local key="CONFIG_PACKAGE_$1"
    sed -i "/^${key}=/d" .config
    echo "# ${key} is not set" >>.config
}

# ---------------------------------------------------------------
# A) 内核态：透明代理 + TUN + socket 诊断所需模块，必须编入固件
#    （刷后 apk 装 luci-app-openclash 时，这些 kmod 不再从官方源拉取）
# ---------------------------------------------------------------
for p in \
    kmod-tun \
    kmod-inet-diag \
    kmod-nft-core \
    kmod-nft-nat \
    kmod-nft-tproxy \
    kmod-nf-nat \
    kmod-nf-tproxy \
    kmod-nf-conntrack \
    kmod-nf-conntrack-netlink \
    ; do
    add_pkg "${p}"
done

# ---------------------------------------------------------------
# B) A/B 升级链：btrfs 内核支持 + 用户态工具
#    ophub 的 openwrt-update-amlogic 依赖 mount -t btrfs 与 mkfs.btrfs
#    缺其中任一项，下一次 A/B 升级就会失败
# ---------------------------------------------------------------
add_pkg "kmod-fs-btrfs"
add_pkg "btrfs-progs"

# 内核内建 btrfs（双保险，防止首启阶段模块尚未加载导致 rootfs 挂不上）
for k in \
    "CONFIG_KERNEL_BTRFS_FS" \
    "CONFIG_KERNEL_BTRFS_FS_POSIX_ACL" \
    ; do
    sed -i "/^${k}=/d" .config
    sed -i "/^# ${k} is not set/d" .config
    echo "${k}=y" >>.config
done
# btrfs-progs 的 zstd 支持（ophub 镜像 rootfs 用 compress=zstd:6）
sed -i "/^CONFIG_BTRFS_PROGS_ZSTD=/d" .config
echo "CONFIG_BTRFS_PROGS_ZSTD=y" >>.config

# ---------------------------------------------------------------
# C) 少量用户态兜底包（官方 defconfig 已含者重复设置无害）
#    dnsmasq-full: OpenClash 需要 DNS 接管能力；luci-compat: LuCI 旧接口兼容
# ---------------------------------------------------------------
for p in \
    dnsmasq-full \
    luci-compat \
    ; do
    add_pkg "${p}"
done

# ---------------------------------------------------------------
# D) OpenClash 本体：本版一律不编（刷后 apk 装）
# ---------------------------------------------------------------
if [[ "${WITH_OPENCLASH}" == "true" ]]; then
    rm -rf package/luci-app-openclash /tmp/oc-src
    if git clone --depth 1 https://github.com/vernesong/OpenClash.git /tmp/oc-src \
        && [[ -d /tmp/oc-src/luci-app-openclash ]]; then
        cp -rf /tmp/oc-src/luci-app-openclash package/luci-app-openclash
        add_pkg "luci-app-openclash"
        echo "[ok] luci-app-openclash 已编入固件"
    else
        echo "[!] clone 失败，回退为不编 OpenClash"
        del_pkg "luci-app-openclash"
    fi
    rm -rf /tmp/oc-src
else
    del_pkg "luci-app-openclash"
    echo "[i] 不编译 OpenClash 本体，仅编入内核模块与 btrfs 支持"
fi

# ---------------------------------------------------------------
# E) 可选 mihomo 核心预置（默认关闭，不涉及任何订阅/节点/密钥）
# ---------------------------------------------------------------
if [[ "${PRELOAD_MIHOMO}" == "true" ]]; then
    mkdir -p files/etc/openclash/core
    oc_core_url="https://github.com/vernesong/OpenClash/raw/core/master/meta/clash-linux-arm64.tar.gz"
    if curl -fsSL -m 180 "${oc_core_url}" -o /tmp/oc_core.tar.gz; then
        tar -xzf /tmp/oc_core.tar.gz -C files/etc/openclash/core/ && chmod 755 files/etc/openclash/core/* 2>/dev/null
        echo "[ok] mihomo core preloaded"
    else
        echo "[!] mihomo core 下载失败，跳过"
    fi
    rm -f /tmp/oc_core.tar.gz
fi
#
# ------------------------------- 本项目追加段 ends -------------------------------

# ------------------------------- Additional customizations（官方逻辑，必须有） -------------------------------
# luci-app-amlogic：A/B 固件升级与内核切换的唯一入口，删掉就没法在线升级
rm -rf package/luci-app-amlogic
git clone -b main https://github.com/ophub/luci-app-amlogic.git package/luci-app-amlogic
add_pkg "luci-app-amlogic"
# ------------------------------- Additional customizations ends -------------------------------

# ------------------------------- 编译结果自检 -------------------------------
echo "==================== diy-part2 自检 ===================="
for k in \
    CONFIG_PACKAGE_kmod-tun \
    CONFIG_PACKAGE_kmod-nft-tproxy \
    CONFIG_PACKAGE_kmod-fs-btrfs \
    CONFIG_PACKAGE_btrfs-progs \
    CONFIG_KERNEL_BTRFS_FS \
    CONFIG_PACKAGE_luci-app-amlogic \
    ; do
    printf "%-40s %s\n" "${k}" "$(grep -E "^${k}=" .config || echo MISSING)"
done
echo "======================================================="
