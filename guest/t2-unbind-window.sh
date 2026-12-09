#!/bin/bash
# TEST ONLY: unbind cxl_mem from the memdev of a kernel-enabled Type 2
# device, either before a cxl_bus reset or inside its window. Shows whether
# the restore puts back HDM global enable and DVSEC Mem_Enable.
# Needs the test kernel (pci_cxl_test.window_delay_ms) and a device
# prepared with t2-kernel-enable.py before the driver loaded.
# Usage: [METHOD=cxl_reset] t2-unbind-window.sh <type2-bdf> <outside|inside>
#   METHOD defaults to cxl_bus
set -u
cd "$(dirname "$0")"
DEV=$1 MODE=$2 D=/sys/bus/pci/devices/$1
P=/sys/module/pci_cxl_test/parameters
up() { cut -d' ' -f1 /proc/uptime; }
show() { echo "== $1 (uptime $(up))"; ./hdm-regs2.py "$DEV";
	 lspci -s "${DEV#0000:}" -vvv | grep -m1 "CXLCtl:";
	 echo "   $MEM driver: $(basename "$(readlink /sys/bus/cxl/devices/$MEM/driver 2>/dev/null)" 2>/dev/null)"; }
MEM=$(basename "$(ls -d "$D"/mem* | head -1)")
unbind() { echo "$MEM" > /sys/bus/cxl/drivers/cxl_mem/unbind; echo "  cxl_mem unbind rc=$? at $(up)"; }

echo "dev=$DEV mem=$MEM mode=$MODE"
show "before"
echo ${METHOD:-cxl_bus} > "$D/reset_method"
dmesg -C
if [ "$MODE" = outside ]; then
	unbind
	show "after unbind, before reset"
	echo 1 > "$D/reset"; echo "reset rc=$? at $(up)"
else
	echo 6000 > $P/window_delay_ms
	( echo 1 > "$D/reset"; echo "reset rc=$? at $(up)" ) &
	until dmesg | grep -q "TEST: window open"; do sleep 0.1; done
	echo "window open at $(up)"
	unbind
	wait
	echo 0 > $P/window_delay_ms
fi
echo default > "$D/reset_method"
show "after reset"
echo "== dmesg"
dmesg | grep -E "TEST|failed|error" | cut -c1-140
