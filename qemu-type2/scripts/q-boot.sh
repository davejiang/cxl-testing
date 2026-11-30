#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Boot the multi-function QEMU Type2 VM, run q-run.sh <case>, power off.
t=$1; O="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
pkill -F /tmp/rq_0.pid 2>/dev/null; sleep 1
KIT=$(cd $(dirname $0)/.. && pwd)
cd ${LINUX_DIR:?set LINUX_DIR to the kernel tree run_qemu builds}; REBUILD=${REBUILD:-none}; export KIT LINUX_DIR REBUILD
setsid bash -c 'echo $$ > /tmp/rq_0.pid; exec env qemu=$KIT/scripts/qemu-type2-mpf-wrap.sh run_qemu.sh --rebuild=${REBUILD:-none} --preset=small --instance=0 --log=/tmp/rq_0.log --qmp --cxl-debug $LINUX_DIR' > /tmp/rq_0.manual.log 2>&1 < /dev/null &
for i in $(seq 75); do timeout 5 ssh -p 10022 $O -o ConnectTimeout=3 root@localhost true 2>/dev/null && break; sleep 4; done
scp -q -P 10022 $O $KIT/scripts/q-run.sh ${DRIVER_DIR:-$KIT/driver}/cxl_type2_test.ko root@localhost:/root/
timeout ${CASE_TIMEOUT:-300} ssh -p 10022 $O root@localhost "RAW=$RAW bash /root/q-run.sh $t" ; rc=$?; echo "RUN_RC $rc"
if [ $rc -ne 0 ]; then
	timeout 30 ssh -p 10022 $O root@localhost "echo HUNG_TASKS \$(dmesg | grep -c 'blocked for more'); dmesg | grep -B2 -A28 'blocked for more' | grep -vE ' \\? ' | head -120"
	timeout 20 ssh -p 10022 $O root@localhost "echo D_STATE; for p in \$(ps -eo pid,stat | awk '\$2 ~ /D/ {print \$1}'); do echo \"== \$p \$(cat /proc/\$p/comm) \$(tr '\\\\0' ' ' < /proc/\$p/cmdline)\"; cat /proc/\$p/stack; done; echo RAW_DMESG; dmesg | grep -E '36:00|37:00|unregister_region|defunct|cxl_acpi|WARNING' | tail -40"
	timeout 20 ssh -p 10022 $O root@localhost "echo OOPS_REPORT; dmesg | grep -B5 -A45 -m1 -E 'BUG:|Oops|general protection|cut here' | grep -vE ' \\? '"
	timeout 20 ssh -p 10022 $O root@localhost "echo w > /proc/sysrq-trigger; dmesg | tail -150 | grep -E '^\\[|task:' | head -150" > /dev/null 2>&1
fi
timeout 15 ssh -p 10022 $O root@localhost poweroff 2>/dev/null; sleep 8
pkill -F /tmp/rq_0.pid 2>/dev/null; pkill -f 'hostfwd=tcp::10022-:22' 2>/dev/null; sleep 2
