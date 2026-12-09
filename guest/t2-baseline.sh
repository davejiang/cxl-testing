#!/bin/bash
# Load the Type 2 test driver and show the device state.
# Usage: t2-baseline.sh <type2-bdf>
set -u
cd "$(dirname "$0")"
DEV=$1
modprobe -a cxl_acpi cxl_port cxl_mem 2>/dev/null
insmod ./cxl_type2_test.ko 2>&1
sleep 2
dmesg | grep -E "TYPE2 TEST|cxl_type2_test" | tail -3
echo "reset_method: $(cat /sys/bus/pci/devices/$DEV/reset_method)"
lspci -s "${DEV#0000:}" -vvv | grep -E "CXLCap:|CXLCtl:" | head -2
./hdm-regs2.py "$DEV"
MEM=$(basename "$(ls -d /sys/bus/pci/devices/$DEV/mem* 2>/dev/null | head -1)" 2>/dev/null)
echo "memdev: ${MEM:-none} driver: $(basename "$(readlink /sys/bus/cxl/devices/$MEM/driver 2>/dev/null)" 2>/dev/null)"
cxl list -R 2>/dev/null | grep -E '"region"|decode_state|size' | head -8
