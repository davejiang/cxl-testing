#!/bin/bash
# TEST ONLY (v18 finding 3): region decommit after prepare but before
# regs_offline (Memory Space already off), then a forced abort.
# Needs x-fw-no-lock=on and cxl_type2_test.ko classdev=1 with cxl_mem bound.
# Usage: t3-offline-gap.sh <type2-bdf> <cxl_bus|cxl_reset> <inside|outside>
set -u
cd "$(dirname "$0")"
DEV=$1 M=$2 MODE=$3 D=/sys/bus/pci/devices/$1
P=/sys/module/pci_cxl_test/parameters
up() { cut -d' ' -f1 /proc/uptime; }
. ./t3-region.sh
show() { echo "== $1 (uptime $(up))"; ./hdm-regs2.py "$DEV";
	 echo "   $REG commit=$(cat $R/commit)"; }
echo "dev=$DEV mem=$MEM region=$REG method=$M mode=$MODE"
show "before"
[ -e "$R/driver" ] && { echo "$REG" > /sys/bus/cxl/drivers/cxl_region/unbind; echo "region unbind rc=$?"; }
echo "$M" > "$D/reset_method"
echo 1 > $P/force_abort
dmesg -C
if [ "$MODE" = outside ]; then
	echo 0 > "$R/commit"; echo "commit=0 rc=$? at $(up)"
	show "after commit=0, before reset"
	echo 1 > "$D/reset"; echo "reset rc=$? at $(up)"
else
	echo 6000 > $P/offline_delay_ms
	( echo 1 > "$D/reset"; echo "reset rc=$? at $(up)" ) &
	until dmesg | grep -q "TEST: pending, not offline"; do sleep 0.1; done
	echo "gap open at $(up)"
	echo 0 > "$R/commit"; echo "  commit=0 rc=$? at $(up)"
	wait
	echo 0 > $P/offline_delay_ms
fi
echo 0 > $P/force_abort
echo default > "$D/reset_method"
show "after aborted reset"
echo "== dmesg"
dmesg | grep -E "TEST|fail|error" | cut -c1-160 | head -20
