#!/bin/bash
id
df -h
free -h
cat /proc/cpuinfo

echo "update submodules"
# git submodule update --init --recursive --remote || { echo "submodule update failed"; exit 1; }
git submodule update --init --recursive || { echo "submodule init failed"; exit 1; }

if [ -d "immortalwrt" ]; then
    echo "repo dir exists"
    cd immortalwrt
    git pull || { echo "git pull failed"; exit 1; }
    git reset --hard HEAD
    git clean -fd
else
    echo "repo dir not exists"
    git clone -b openwrt-25.12 --single-branch --filter=blob:none "https://github.com/immortalwrt/immortalwrt" || { echo "git clone failed"; exit 1; }
    cd immortalwrt
fi

# reset to 8f6bf3907696dc7de78d1da5e25e0fda223497e8 due to framebuffer compatibility issue
# git reset --hard 8f6bf3907696dc7de78d1da5e25e0fda223497e8

# echo "Lock Kernel version to 6.6.119"
# echo "LINUX_VERSION-6.6 = .119" > include/kernel-6.6
# echo "LINUX_KERNEL_HASH-6.6.119 = 3da09b980bb404cc28793479bb2d6c636522679215ffa65a04c893575253e5e8" >> include/kernel-6.6

# echo "Reset kernel patches to 6.6.119 state"
# git checkout 581050ce4e1f28a8e371cbd090f48945e02d4448 -- target/linux/rockchip/patches-6.6/
# git restore --source=c434d02009649241e58e615d8c0666730bf01655 target/linux/generic/
# git restore --source=c434d02009649241e58e615d8c0666730bf01655 target/linux/rockchip/

echo "add feeds"
cat feeds.conf.default > feeds.conf
echo "" >> feeds.conf
echo "src-git qmodem https://github.com/FUjr/QModem.git;stable" >> feeds.conf
# echo "src-git qmodem https://github.com/zzzz0317/QModem.git;v3.0.2" >> feeds.conf
echo "src-git istore https://github.com/linkease/istore;main" >> feeds.conf
echo "update files"
rm -rf files
cp -r ../files .

# WLAN Compatibility Fix
mkdir -p ./files/lib/wifi/
cp package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc ./files/lib/wifi/mac80211.uc
sed -i 's/const bands_order = \[ "6G", "5G", "2G" \];/const bands_order = [ "2G", "5G", "6G" ];/' ./files/lib/wifi/mac80211.uc
echo "diff lib/wifi/mac80211.uc with builder repo:"
diff ../files/lib/wifi/mac80211.uc ./files/lib/wifi/mac80211.uc
echo "diff lib/wifi/mac80211.uc with immortalwrt repo:"
diff package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc ./files/lib/wifi/mac80211.uc

# Add TD-TECH option id patch
echo "add TD-TECH option id patch"
cp ../999-add-TD-TECH-option-id.patch ./target/linux/rockchip/patches-6.12/999-add-TD-TECH-option-id.patch
ls -lah ./target/linux/rockchip/patches-6.12/999-add-TD-TECH-option-id.patch

# 6.12.121 起 phy-rockchip-snps-pcie3.c 的 poll 超时参数改了，上游 700 patch hunk4 不再适用，这里覆盖成修好的版本
if [ -f ../700-phy-rockchip-snps-pcie3-rk3568-update-fw-when-init.patch ]; then
    cp ../700-phy-rockchip-snps-pcie3-rk3568-update-fw-when-init.patch ./target/linux/rockchip/patches-6.12/700-phy-rockchip-snps-pcie3-rk3568-update-fw-when-init.patch
fi

if [ -f "feeds/packages/lang/rust/Makefile" ]; then
   bash -c "cd feeds/packages && git checkout -- \"lang/rust/Makefile\""
fi

echo "update feeds"
./scripts/feeds update -a || { echo "update feeds failed"; exit 1; }
echo "install feeds"
./scripts/feeds install -a || { echo "install feeds failed"; exit 1; }
./scripts/feeds install -a -f -p qmodem || { echo "install qmodem feeds failed"; exit 1; }

# --- DW5934e / T99W640 qmodem 适配补丁 ---
# 1) qmodem 的 pcie_mhi 驱动加入 Foxconn 105b:e11d/e11e PCI ID、ADB MHI 通道和 SDX7X MBIM TCI 112 映射
# 2) Foxconn 运营商查询遇到 ???? 时回退数字 PLMN 模式（T99W640 显示中国联通）
# 3) MHI 模式空 APN 时自动使用 quectel-CM-M 的 auto APN 选择
echo "apply qmodem DW5934e patch"
QMODEM_PATCH="$(pwd)/../qmodem-dw5934e.patch"
if [ -f "$QMODEM_PATCH" ]; then
    if git -C feeds/qmodem apply --check "$QMODEM_PATCH" 2>/dev/null; then
        git -C feeds/qmodem apply "$QMODEM_PATCH"
    elif git -C feeds/qmodem apply --reverse --check "$QMODEM_PATCH" 2>/dev/null; then
        echo "qmodem DW5934e patch already applied"
    else
        echo "qmodem DW5934e patch failed to apply" >&2
        exit 1
    fi
fi

# --- libqmi: 只有 main 分支带 FOXAP (QMI 服务 0xE4)，DW5934e 的 FCC 解锁需要 ---
# 1.40 尚未发版，main 当前为 1.39.1，锁定 commit 保证可复现
echo "bump libqmi to main for FOXAP support"
QMI_COMMIT=1cad48593c8335b9b18992f97bf5320b110a112a
sed -i "s/^PKG_VERSION:=.*/PKG_VERSION:=1.39.1/" feeds/packages/libs/libqmi/Makefile
sed -i "s/^PKG_SOURCE_VERSION:=.*/PKG_SOURCE_VERSION:=${QMI_COMMIT}/" feeds/packages/libs/libqmi/Makefile
sed -i "s/^PKG_MIRROR_HASH:=.*/PKG_MIRROR_HASH:=skip/" feeds/packages/libs/libqmi/Makefile
grep -E '^(PKG_VERSION|PKG_SOURCE_VERSION|PKG_MIRROR_HASH)' feeds/packages/libs/libqmi/Makefile || exit 1

if [ -L "package/zz-packages" ]; then
    echo "package/zz-packages is already a symlink"
else
    if [ -d "package/zz-packages" ]; then
        echo "package/zz-packages directory exists, removing it"
        rm -rf package/zz-packages
    fi
    ln -s ../../zz-packages package/zz-packages
    echo "Created symlink package/zz-packages -> ../../zz-packages"
fi

# echo "Fix Rust build remove CI LLVM download"
# if [ -f "feeds/packages/lang/rust/Makefile" ]; then
#     sed -i 's/download-ci-llvm=true/download-ci-llvm=false/g' "feeds/packages/lang/rust/Makefile"
# fi
