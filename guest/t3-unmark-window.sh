#!/bin/bash
# TEST ONLY (v18 finding 4): region commit after cxl_reset_hdm_unmark() but
# before the "cxl_reset" reservations are released, then bind cxl_region.
# Needs x-fw-no-lock=on, cxl_type2_test.ko classdev=1, region uncommitted.
# Usage: t3-unmark-window.sh <type2-bdf> <cxl_bus|cxl_reset>
set -u
cd "$(dirname "$0")"
DEV=$1 M=$2 D=/sys/bus/pci/devices/$1
P=/sys/module/pci_cxl_test/parameters
up() { cut -d' ' -f1 /proc/uptime; }
. ./t3-region.sh
show() { echo "== $1 (uptime $(up))"; ./hdm-regs2.py "$DEV";
	 echo "   $REG commit=$(cat $R/commit) driver=$(basename "$(readlink $R/driver 2>/dev/null)" 2>/dev/null)"; }
echo "dev=$DEV mem=$MEM region=$REG method=$M"
[ -e "$R/driver" ] && { echo "$REG" > /sys/bus/cxl/drivers/cxl_region/unbind; echo "region unbind rc=$?"; }
[ "$(cat $R/commit)" = 1 ] && { echo 0 > "$R/commit"; echo "commit=0 rc=$?"; }
show "before"
echo "$M" > "$D/reset_method"
echo 6000 > $P/unmark_delay_ms
dmesg -C
( echo 1 > "$D/reset"; echo "reset rc=$? at $(up)" ) &
until dmesg | grep -q "TEST: unmarked"; do sleep 0.1; done
echo "unmark window open at $(up)"
echo "  iomem cxl_reset: $(grep -c cxl_reset /proc/iomem)"
echo 1 > "$R/commit"; echo "  commit=1 rc=$? at $(up)"
echo "$REG" > /sys/bus/cxl/drivers/cxl_region/bind; echo "  region bind rc=$? at $(up)"
wait
echo 0 > $P/unmark_delay_ms
echo default > "$D/reset_method"
show "after reset"
echo "  iomem cxl_reset: $(grep -c cxl_reset /proc/iomem)"
grep -B1 -A3 "$REG\|cxl_reset" /proc/iomem | head -12
echo "== dmesg"
dmesg | grep -E "TEST|fail|error|EBUSY|-16|dax|probe of" | cut -c1-160 | head -30
