#!/bin/bash
# TEST ONLY (v18 finding 2): cxl_mem bind (endpoint port probe and decoder
# enumeration) inside a reset window. Needs a locked firmware decoder so the
# outside unbind leaves the decoder and its cached settings committed.
# Usage: t3-rebind-window.sh <type2-bdf> <cxl_bus|cxl_reset> <inside|outside>
set -u
cd "$(dirname "$0")"
DEV=$1 M=$2 MODE=$3 D=/sys/bus/pci/devices/$1
P=/sys/module/pci_cxl_test/parameters
up() { cut -d' ' -f1 /proc/uptime; }
MEM=$(basename "$(ls -d "$D"/mem* | head -1)")
show() { echo "== $1 (uptime $(up))"; ./hdm-regs2.py "$DEV";
	 echo "   $MEM driver: $(basename "$(readlink /sys/bus/cxl/devices/$MEM/driver 2>/dev/null)" 2>/dev/null)," \
	      "endpoint: $(basename "$(readlink -f /sys/bus/cxl/devices/$MEM/endpoint 2>/dev/null)" 2>/dev/null)"; }
bind() { echo "$MEM" > /sys/bus/cxl/drivers/cxl_mem/bind; echo "  cxl_mem bind rc=$? at $(up)"; }
echo "dev=$DEV mem=$MEM method=$M mode=$MODE"
show "before"
echo "$MEM" > /sys/bus/cxl/drivers/cxl_mem/unbind; echo "cxl_mem unbind rc=$?"
show "after unbind"
echo "$M" > "$D/reset_method"
dmesg -C
if [ "$MODE" = outside ]; then
	bind; sleep 1
	. ./t3-region.sh
	[ -e "$R/driver" ] && { echo "$REG" > /sys/bus/cxl/drivers/cxl_region/unbind; echo "  $REG unbind rc=$?"; }
	show "after bind, before reset"
	echo 1 > "$D/reset"; echo "reset rc=$? at $(up)"
else
	echo 6000 > $P/window_delay_ms
	( echo 1 > "$D/reset"; echo "reset rc=$? at $(up)" ) &
	until dmesg | grep -q "TEST: window open"; do sleep 0.1; done
	echo "window open at $(up)"
	bind
	wait
	echo 0 > $P/window_delay_ms
fi
echo default > "$D/reset_method"
sleep 1
show "after reset"
echo "== dmesg"
dmesg | grep -vE "calling|initcall" | grep -E "TEST|fail|error|decoder|endpoint|count|cache" | cut -c1-160 | head -30
