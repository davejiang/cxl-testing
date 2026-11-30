#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# run_qemu's $qemu: enable CXL on the machine and add a Type 2 topology.
#   cxl.0: cxl-rp hb0rp0 -> cxl-type2 (256M) at 00.0 + edu at 00.1/00.2,
#          cxl-rp hb0rp1 -> cxl-type3 vmem; window 0 targets cxl.0 only
#   cxl.1: cxl-rp hb1rp0 -> cxl-type3 pmem, cxl-rp hb1rp1 -> cxl-type3 vmem
# Run run_qemu without --cxl so it adds no CXL devices of its own.
Q=${QEMU_TYPE2:?set QEMU_TYPE2 to the qemu-system-x86_64 built from the cxl-type2 RFC}
B=${CXL_BACKING_DIR:?set CXL_BACKING_DIR to a directory for the memory backend files}
args=()
for a in "$@"; do
	case "$a" in
	q35,accel=kvm,*) [[ $a == *cxl=on* ]] || a="$a,cxl=on" ;;
	esac
	args+=("$a")
done
exec "$Q" "${args[@]}" \
	-object memory-backend-ram,id=t2mem0,size=256M \
	-object memory-backend-file,id=t3pmem0,share=on,mem-path=$B/cxltest0.raw,size=256M \
	-object memory-backend-file,id=t3lsa0,share=on,mem-path=$B/lsa0.raw,size=128K \
	-object memory-backend-file,id=t3vmem1,share=on,mem-path=$B/cxltest1.raw,size=256M \
	-object memory-backend-file,id=t3lsa1,share=on,mem-path=$B/lsa1.raw,size=128K \
	-object memory-backend-file,id=t3vmem2,share=on,mem-path=$B/cxltest2.raw,size=256M \
	-object memory-backend-file,id=t3lsa2,share=on,mem-path=$B/lsa2.raw,size=128K \
	-device pxb-cxl,id=cxl.0,bus=pcie.0,bus_nr=53 \
	-device cxl-rp,id=hb0rp0,bus=cxl.0,chassis=0,slot=0,port=0 \
	-device cxl-type2,bus=hb0rp0,addr=00.0,multifunction=on,volatile-memdev=t2mem0,id=cxl-t2,fmw-index=0${T2_EXTRA:-} \
	-device edu,bus=hb0rp0,addr=00.1 \
	-device edu,bus=hb0rp0,addr=00.2 \
	-device cxl-rp,id=hb0rp1,bus=cxl.0,chassis=0,slot=1,port=1 \
	-device cxl-type3,bus=hb0rp1,volatile-memdev=t3vmem2,lsa=t3lsa2,id=cxl-vmem2 \
	-device pxb-cxl,id=cxl.1,bus=pcie.0,bus_nr=191 \
	-device cxl-rp,id=hb1rp0,bus=cxl.1,chassis=0,slot=2,port=0 \
	-device cxl-rp,id=hb1rp1,bus=cxl.1,chassis=0,slot=3,port=1 \
	-device cxl-type3,bus=hb1rp0,persistent-memdev=t3pmem0,lsa=t3lsa0,id=cxl-pmem0 \
	-device cxl-type3,bus=hb1rp1,volatile-memdev=t3vmem1,lsa=t3lsa1,id=cxl-vmem1 \
	-M cxl-fmw.0.targets.0=cxl.0,cxl-fmw.0.size=4G,cxl-fmw.1.targets.0=cxl.1,cxl-fmw.1.size=4G
