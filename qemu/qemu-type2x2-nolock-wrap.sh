#!/bin/bash
# run_qemu's $qemu: enable CXL on the machine and add two Type 2 devices,
# no type3. TEST ONLY: cxl-t2 keeps its firmware decoder unlocked (x-fw-no-lock). The RFC allows one cxl-type2 per pxb-cxl, each with its own window.
#   cxl.0: cxl-rp hb0rp0 (slot 0) -> cxl-type2 cxl-t2  (256M), window 0
#   cxl.1: cxl-rp hb1rp0 (slot 2) -> cxl-type2 cxl-t2b (256M), window 1
# Run run_qemu without --cxl so it adds no CXL devices of its own.
Q=${QEMU_BIN:?set QEMU_BIN to the cxl-type2-reset-repro qemu-system-x86_64}
args=()
for a in "$@"; do
	case "$a" in
	q35,accel=kvm,*) [[ $a == *cxl=on* ]] || a="$a,cxl=on" ;;
	esac
	args+=("$a")
done
exec "$Q" "${args[@]}" \
	-object memory-backend-ram,id=t2mem0,size=256M \
	-object memory-backend-ram,id=t2mem1,size=256M \
	-device pxb-cxl,id=cxl.0,bus=pcie.0,bus_nr=53 \
	-device cxl-rp,id=hb0rp0,bus=cxl.0,chassis=0,slot=0,port=0 \
	-device cxl-type2,bus=hb0rp0,volatile-memdev=t2mem0,id=cxl-t2,fmw-index=0,x-fw-no-lock=on \
	-device pxb-cxl,id=cxl.1,bus=pcie.0,bus_nr=191 \
	-device cxl-rp,id=hb1rp0,bus=cxl.1,chassis=0,slot=2,port=0 \
	-device cxl-type2,bus=hb1rp0,volatile-memdev=t2mem1,id=cxl-t2b,fmw-index=1 \
	-M cxl-fmw.0.targets.0=cxl.0,cxl-fmw.0.size=4G,cxl-fmw.1.targets.0=cxl.1,cxl-fmw.1.size=4G
