#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# QEMU Type2 multi-function test cases, ported from the cxl_test scripts.
# Topology (qemu-type2-mpf-wrap.sh): cxl-type2 PF0 at 36:00.0, edu functions
# at 36:00.1/.2, cxl-type3 on a second root port of the same host bridge.
# Usage: q-run.sh <case>   (one case per boot)
T=/sys/kernel/tracing; B=/sys/bus/cxl/devices; PD=/sys/bus/pci/devices
D0=/sys/bus/pci/drivers/cxl_type2_test; DF=/sys/bus/pci/drivers/cxl_type2_fn
PM=/sys/module/cxl_type2_test/parameters
ACPI=/sys/bus/platform/drivers/cxl_acpi; AD=ACPI0017:00
case=$1; shift
cd /root

PF0=$(lspci -D -n -d 1b36:0017 | awk '{print $1; exit}')
FN1=${PF0%.0}.1; FN2=${PF0%.0}.2
T3=$(lspci -D -n -d 8086:0d93 | awk '{print $1}' | while read d; do
	[ "$(basename $(readlink -f $PD/$d/..))" != "$(basename $(readlink -f $PD/$PF0/..))" ] &&
	[ "$(readlink -f $PD/$d/../..)" = "$(readlink -f $PD/$PF0/../..)" ] && echo $d; done | head -1)

U=/lib/modules/$(uname -r)/updates
if [ -d $U ]; then
	modprobe -r cxl_test cxl_mock_mem cxl_pci dax_cxl dax_hmem cxl_acpi cxl_pmem cxl_mem cxl_port cxl_mock 2>/dev/null
	modprobe -r cxl_core 2>/dev/null
	lsmod | grep -qE '^cxl' && { echo "STILL LOADED"; lsmod | grep cxl; exit 1; }
	rm -rf $U; depmod -a
fi
modprobe -r cxl_pci 2>/dev/null
echo 25 > /proc/sys/kernel/hung_task_timeout_secs

drv() { basename "$(readlink $PD/$1/driver 2>/dev/null)" 2>/dev/null; }
st() { echo "pf0=$(drv $PF0) fn1=$(drv $FN1) fn2=$(drv $FN2)"; }
iom() { grep -E ' : region|cxl_type2' /proc/iomem | tr -s ' ' | tr '\n' ';'; }
regions() { ls $B 2>/dev/null | grep '^region' | tr '\n' ' '; }
kp() {	echo 0 > $T/tracing_on; echo > $T/kprobe_events
	for f in cxl_region_release cxl_port_release cxl_memdev_release cxld_unregister unregister_region cxl_endpoint_decoder_release cxl_switch_decoder_release; do
		echo "p:kp_$f $f name=+0(+0(\$arg1)):string" >> $T/kprobe_events
	done
	echo 1 > $T/events/kprobes/enable; echo > $T/trace; echo 1 > $T/tracing_on; }
nm() { grep -v '^#' $T/trace | grep -oE "kp_$1: \([^)]*\) name=\"[^\"]*\"" | sed -E 's/.*name="([^"]*)"/\1/' | sort | tr '\n' ' '; }
load() {	# load [driver params]
	modprobe -a cxl_acpi cxl_port cxl_mem || exit 1
	kp; dmesg -C
	insmod ./cxl_type2_test.ko "$@" || exit 1
	for i in $(seq 60); do [ -n "$(regions)" ] && [ -e $PD/$PF0/driver ] && break; sleep 0.25; done
	sleep 1
	MD=$(basename "$(ls -d $PD/$PF0/mem* 2>/dev/null | head -1)")
	EP=$(for e in $B/endpoint*; do [ "$(basename $(readlink -f $e/uport))" = "$MD" ] && basename $e; done)
	HB=$( [ -n "$EP" ] && basename $(readlink -f $B/$EP/..))
	RG=$(ls $B | grep '^region' | head -1); RD=$( [ -n "$RG" ] && basename $(readlink -f $B/$RG/..))
	echo "SETUP pf0=$PF0 t3=$T3 md=$MD ep=$EP hb=$HB region=$RG rd=$RD $(st)"; }
trig() {
	case $1 in
	accel)    echo $PF0 > $D0/unbind ;;
	fn)       echo $FN1 > $DF/unbind ;;
	memdev)   echo $MD > /sys/bus/cxl/drivers/cxl_mem/unbind ;;
	endpoint) echo $EP > /sys/bus/cxl/drivers/cxl_port/unbind ;;
	parent)   echo $HB > /sys/bus/cxl/drivers/cxl_port/unbind ;;
	region)   echo $RG > /sys/bus/cxl/drivers/cxl_region/unbind ;;
	delete)   echo $RG > $B/$RD/delete_region ;;
	acpi)     echo $AD > $ACPI/unbind ;;
	rmmod)    rmmod cxl_acpi ;;
	pciremove) echo 1 > $PD/$PF0/remove ;;
	slotremove) echo 1 > $(readlink -f $PD/$PF0/..)/remove ;;
	esac; }
teardown() {
	for d in $FN1 $FN2; do [ -e $PD/$d/driver ] && echo $d > $DF/unbind; done
	[ -e $PD/$PF0/driver ] && echo $PF0 > $D0/unbind
	rmmod cxl_type2_test 2>/dev/null
	[ -e $ACPI/$AD ] && echo $AD > $ACPI/unbind
	echo 1 > /sys/bus/cxl/flush 2>/dev/null; sleep 2; }
report() {
	echo "END $(st) regions=[$(regions)] iomem=[$(iom)]"
	echo "UNREGISTERED $(nm cxld_unregister)"
	echo "RELEASED_PORTS $(nm cxl_port_release)"
	echo "RELEASED_MEMDEVS $(nm cxl_memdev_release) RELEASED_REGIONS $(nm cxl_region_release)"
	dmesg | grep -E "probe: HPA|remove: HPA|defunct until|register rc|VIOLATION|failing after|binding without|cannot insert|BUG|KASAN|WARNING|INFO: task|Oops" |
		sed -E 's/^\[ *[0-9.]+\] //; s/cxl_type2_(test|fn) //; s/ \[range [^]]*\]//' | cut -c1-130 | sed 's/^/DMESG /'
	echo "SPLATS $(journalctl -k -b --no-pager | grep -cE '(^|[^A-Z])BUG: |WARNING:|Call Trace|circular locking|blocked for more')"
	[ -z "$RAW" ] || journalctl -k -b --no-pager -o short-monotonic | grep -E "36:00|37:00|unregister_region|defunct|devm_cxl_probe_mem|cxl_acpi|WARNING" | grep -v "cxl_probe_component_regs\|cxl_probe_regs" | sed 's/^/RAW /' | cut -c1-200; }
t3_pci() {	# bind the same-HB Type3 to cxl_pci
	modprobe cxl_pci; for i in $(seq 40); do ls -d $PD/$T3/mem* >/dev/null 2>&1 && break; sleep 0.25; done; sleep 1
	T3MD=$(basename "$(ls -d $PD/$T3/mem* 2>/dev/null | head -1)"); echo "T3 $T3 driver=$(drv $T3) memdev=$T3MD"; }
ramregion() {	# ramregion <size> on $RD with $T3MD
	local R; R=$(cat $B/$RD/create_ram_region); echo $R > $B/$RD/create_ram_region
	echo 1 > $B/$R/interleave_ways; echo 4096 > $B/$R/interleave_granularity
	echo $1 > $B/$R/size; local rc=$?
	echo "RAMREGION $R size_rc=$rc resource=$(cat $B/$R/resource)"; }

case $case in
# ---- single function: the cxl_test single-PF matrix
sp-*)	t=${case#sp-}; load remove_delay_ms=2000
	for d in $FN1 $FN2; do echo $d > $DF/unbind; done; dmesg -C; echo > $T/trace
	trig $t; echo "TRIGGER $t rc=$?"; echo 1 > /sys/bus/cxl/flush 2>/dev/null; sleep 4
	echo "AFTER $(st) iomem=[$(iom)]"; teardown; report ;;
# ---- multi-function matrix (dmpf.sh)
mp-*)	t=${case#mp-}; load remove_delay_ms=2000 fn_remove_delay_ms=1000; echo "LOADED $(st)"
	dmesg -C; echo > $T/trace
	trig $t; echo "TRIGGER $t rc=$?"; echo 1 > /sys/bus/cxl/flush 2>/dev/null; sleep 5
	echo "AFTER $(st) iomem=[$(iom)]"; teardown; report ;;
# ---- S1: delete_region, new RAM region in the window during remove()
s1)	load remove_delay_ms=4000; t3_pci; for d in $FN1 $FN2; do echo $d > $DF/unbind; done
	echo "TYPE2 $RG resource=$(cat $B/$RG/resource)"; dmesg -C
	echo $RG > $B/$RD/delete_region; echo "delete rc=$?"
	for i in $(seq 40); do dmesg | grep -q "remove: using HPA" && break; sleep 0.1; done
	echo "DURING_REMOVE pf0=$(drv $PF0) iomem=[$(iom)]"
	ramregion $((0x10000000)); sleep 5; echo 1 > /sys/bus/cxl/flush
	echo "AFTER_REMOVE pf0=$(drv $PF0) iomem=[$(iom)]"; report ;;
# ---- S3: cxl_mem unbind + immediate rebind, repeated
s3)	load; for d in $FN1 $FN2; do echo $d > $DF/unbind; done
	for it in 1 2 3 4 5; do dmesg -C
		echo $MD > /sys/bus/cxl/drivers/cxl_mem/unbind; echo $MD > /sys/bus/cxl/drivers/cxl_mem/bind 2>/dev/null; brc=$?
		sleep 2; echo 1 > /sys/bus/cxl/flush
		echo "IT $it bind_rc=$brc pf0=$(drv $PF0) regions=[$(regions)] iomem=[$(iom)] bad=[$(dmesg | grep -E 'VIOLATION|BUG|KASAN|WARNING' | head -1)]"
		[ -e $PD/$PF0/driver ] || echo $PF0 > $D0/bind; sleep 2
		MD=$(basename "$(ls -d $PD/$PF0/mem* 2>/dev/null | head -1)")
	done; teardown; report ;;
# ---- S4: cxl_acpi unbind while remove() runs, then rebind both
s4)	load remove_delay_ms=3000; for d in $FN1 $FN2; do echo $d > $DF/unbind; done; dmesg -C
	(echo $AD > $ACPI/unbind) &
	for i in $(seq 60); do dmesg | grep -q "remove: using HPA" && break; sleep 0.1; done
	echo "DURING_REMOVE iomem=[$(iom)]"; wait; sleep 4; echo 1 > /sys/bus/cxl/flush
	echo "AFTER_REMOVE pf0=$(drv $PF0) iomem=[$(iom)]"
	echo 0 > $PM/remove_delay_ms; echo $AD > $ACPI/bind; sleep 2
	echo $PF0 > $D0/bind; echo "REBIND rc=$?"; sleep 2
	echo "AFTER_REBIND pf0=$(drv $PF0) regions=[$(regions)] iomem=[$(iom)]"; teardown; report ;;
# ---- S8: probe fails after devm_cxl_probe_mem()
s8)	modprobe -a cxl_acpi cxl_port cxl_mem; kp; dmesg -C
	insmod ./cxl_type2_test.ko fail_probe=1; sleep 4
	for it in 2 3; do echo $PF0 > $D0/bind 2>/dev/null; sleep 3; done
	echo "AFTER pf0=$(drv $PF0) regions=[$(regions)] iomem=[$(iom)] failed=$(dmesg | grep -c 'failing after HPA') defunct=$(dmesg | grep -c 'defunct until')"
	teardown; report ;;
# ---- races of the accel unbind against an external trigger (d-race.sh)
race-*)	pair=${case#race-}; load; for d in $FN1 $FN2; do echo $d > $DF/unbind; done
	for it in 1 2 3; do dmesg -C
		case $pair in
		accel_endpoint) (echo $PF0 > $D0/unbind) & (echo $EP > /sys/bus/cxl/drivers/cxl_port/unbind) & ;;
		accel_memdev)   (echo $PF0 > $D0/unbind) & (echo $MD > /sys/bus/cxl/drivers/cxl_mem/unbind) & ;;
		accel_acpi)     (echo $PF0 > $D0/unbind) & (echo $AD > $ACPI/unbind) & ;;
		memdev_endpoint) (echo $MD > /sys/bus/cxl/drivers/cxl_mem/unbind) & (echo $EP > /sys/bus/cxl/drivers/cxl_port/unbind) & ;;
		endpoint_acpi)  (echo $EP > /sys/bus/cxl/drivers/cxl_port/unbind) & (echo $AD > $ACPI/unbind) & ;;
		esac 2>/dev/null
		wait; sleep 2; echo 1 > /sys/bus/cxl/flush 2>/dev/null; sleep 1
		echo "IT $it defunct=$(dmesg | grep -c 'defunct until') pf0=$(drv $PF0) iomem=[$(iom)] bad=[$(dmesg | grep -E 'VIOLATION|BUG|KASAN|WARNING|INFO: task|Oops|cannot insert' | head -1)]"
		[ -e $ACPI/$AD ] || echo $AD > $ACPI/bind; sleep 1
		[ -e $PD/$PF0/driver ] || echo $PF0 > $D0/bind; sleep 2
		MD=$(basename "$(ls -d $PD/$PF0/mem* 2>/dev/null | head -1)")
		EP=$(for e in $B/endpoint*; do [ "$(basename $(readlink -f $e/uport))" = "$MD" ] && basename $e; done)
	done; teardown; report ;;
# ---- rt3: a RAM region takes the Type2 HPA before the accel binds
rt3)	modprobe -a cxl_acpi cxl_port cxl_mem; kp; t3_pci; RD=decoder0.0
	echo "BEFORE_ACCEL regions=[$(regions)]"; ramregion $((0x10000000)); dmesg -C
	insmod ./cxl_type2_test.ko; sleep 3; echo "pf0=$(drv $PF0) regions=[$(regions)] iomem=[$(iom)]"
	dmesg | grep -E "cannot insert|construct|failed|probe" | sed -E 's/^\[ *[0-9.]+\] //' | cut -c1-130 | sed 's/^/DMESG /'
	teardown; report ;;
# ---- rt-ebusy: cxl_mem rebind while the owner's detach is running
ebusy-*) t=${case#ebusy-}; load remove_delay_ms=4000; for d in $FN1 $FN2; do echo $d > $DF/unbind; done; dmesg -C
	case $t in memdev) echo $MD > /sys/bus/cxl/drivers/cxl_mem/unbind ;; endpoint) echo $EP > /sys/bus/cxl/drivers/cxl_port/unbind ;; esac
	for i in $(seq 40); do dmesg | grep -q "remove: using HPA" && break; sleep 0.1; done
	[ $t = endpoint ] && echo $MD > /sys/bus/cxl/drivers/cxl_mem/unbind 2>/dev/null
	echo $MD > /sys/bus/cxl/drivers/cxl_mem/bind 2>/dev/null; echo "CXL_MEM_BIND rc=$?"
	echo "DURING md_driver=$(basename "$(readlink $B/$MD/driver 2>/dev/null)") regions=[$(regions)] iomem=[$(iom)] attach_ebusy=$(dmesg | grep -cE "returned -16|probe of $MD.*16")"
	sleep 6; echo 1 > /sys/bus/cxl/flush; echo "AFTER pf0=$(drv $PF0) regions=[$(regions)] iomem=[$(iom)]"
	dmesg | grep -E "probe of mem" | sed 's/^/DMESG /'; teardown; report ;;
# ---- rt-i2: sysfs can't dismantle a bound attach region
i2)	load; echo "locked=$(cat $B/$RG/locked) target0=$(cat $B/$RG/target0)"
	echo "" > $B/$RG/target0; echo "CLEAR_TARGET0 rc=$? target0=[$(cat $B/$RG/target0)]"
	echo 0 > $B/$RG/size; echo "SIZE0 rc=$?"
	echo "AFTER $(st) iomem=[$(iom)]"; teardown; report ;;
# ---- t2-probefail: bind the accel while cxl_acpi is not bound
probefail) modprobe -a cxl_acpi cxl_port cxl_mem; echo $AD > $ACPI/unbind; kp; dmesg -C
	insmod ./cxl_type2_test.ko; sleep 3; echo "AFTER pf0=$(drv $PF0) $(dmesg | grep -E 'probe of 0000:36:00.0|devm_cxl_probe_mem' | tr '\n' ';')"
	teardown; report ;;
# ---- t3-flag: a Type3 memdev still detaches on endpoint unbind after a cycle
t3flag)	modprobe -a cxl_acpi cxl_port cxl_mem; t3_pci
	A=$T3MD; BB=$(for m in $(ls $B | grep '^mem'); do [ "$m" != "$A" ] && echo $m; done | head -1)
	ep_of() { for e in $B/endpoint*; do [ "$(basename $(readlink -f $e/uport))" = "$1" ] && basename $e; done; }
	echo "INITIAL $A=$(basename "$(readlink $B/$A/driver)") $BB=$(basename "$(readlink $B/$BB/driver)")"
	echo $A > /sys/bus/cxl/drivers/cxl_mem/unbind; echo 1 > /sys/bus/cxl/flush
	echo $A > /sys/bus/cxl/drivers/cxl_mem/bind; echo 1 > /sys/bus/cxl/flush; sleep 1
	EA=$(ep_of $A); EB=$(ep_of $BB); echo $EA > /sys/bus/cxl/drivers/cxl_port/unbind; echo $EB > /sys/bus/cxl/drivers/cxl_port/unbind
	sleep 1; echo 1 > /sys/bus/cxl/flush; sleep 1
	echo "AFTER_EP_UNBIND $A=$(basename "$(readlink $B/$A/driver 2>/dev/null)") $BB=$(basename "$(readlink $B/$BB/driver 2>/dev/null)")"; report ;;
# ---- hpa-reuse: delete_region, then a new RAM region in the same window
hpareuse) load; t3_pci; for d in $FN1 $FN2; do echo $d > $DF/unbind; done
	echo "BEFORE $RG resource=$(cat $B/$RG/resource)"; echo $RG > $B/$RD/delete_region; echo "delete rc=$?"; sleep 3
	echo "AFTER_DELETE pf0=$(drv $PF0) iomem=[$(iom)]"; ramregion $((0x10000000)); echo "IOMEM [$(iom)]"; report ;;
# ---- rt-nocxl: PF0 bound without CXL
nocxl)	modprobe -a cxl_acpi cxl_port cxl_mem; kp; dmesg -C; insmod ./cxl_type2_test.ko pf0_no_cxl=1; sleep 3; echo "LOAD $(st)"
	for d in $FN1 $FN2; do echo $d > $DF/unbind; done; echo $PF0 > $D0/unbind; dmesg -C
	echo $FN1 > /sys/bus/pci/drivers_probe 2>/dev/null; echo "FN1_BEFORE_PF0 $(st)"
	echo $PF0 > $D0/bind; sleep 2; echo "AFTER_PF0_BIND $(st)"; teardown; report ;;
# ---- rt-fnfail A: a function's probe fails after it registered, 3 times
fnfail-a) load fn_fail_probe=1; dmesg -C
	for d in $FN1 $FN2; do echo $d > $DF/unbind 2>/dev/null; done
	for i in 1 2 3; do echo $FN1 > $DF/bind 2>/dev/null; echo "BIND$i rc=$? fn1=$(drv $FN1)"; done
	echo "BEFORE_PF0_UNBIND iomem=[$(iom)]"; echo $PF0 > $D0/unbind; sleep 2; echo 1 > /sys/bus/cxl/flush
	echo "AFTER_PF0_UNBIND iomem=[$(iom)] regions=[$(regions)]"; teardown; report ;;
# ---- rt-fnfail B: the failure lands while the region is defunct
fnfail-b) load; for d in $FN1 $FN2; do echo $d > $DF/unbind; done; dmesg -C
	echo 1 > $PM/fn_fail_probe; echo 4000 > $PM/fn_probe_delay_ms
	(echo $FN1 > $DF/bind 2>/dev/null; echo "FN_BIND rc=$?") & b=$!
	sleep 1; echo $PF0 > $D0/unbind; echo "PF0_UNBIND_DONE iomem=[$(iom)]"
	wait $b; sleep 2; echo 1 > /sys/bus/cxl/flush; echo 0 > $PM/fn_probe_delay_ms; echo 0 > $PM/fn_fail_probe
	echo "AFTER iomem=[$(iom)] fn1=$(drv $FN1) regions=[$(regions)]"; teardown; report ;;
# ---- rt1a: PF0's probe fails after devm_cxl_probe_mem() while a function probes
rt1a)	load; for d in $FN1 $FN2; do echo $d > $DF/unbind; done; echo $PF0 > $D0/unbind; dmesg -C
	echo 3000 > $PM/probe_delay_ms; echo 1 > $PM/fail_probe
	(echo $PF0 > /sys/bus/pci/drivers_probe 2>/dev/null) & p=$!; sleep 1
	echo 6000 > $PM/fn_probe_delay_ms; (echo $FN1 > $DF/bind 2>/dev/null) & f=$!
	sleep 8; al() { kill -0 $1 2>/dev/null && echo running || echo done; }
	echo "AFTER_8S pf0_bind=$(al $p) fn1_bind=$(al $f) $(st)"; wait $p $f
	echo 0 > $PM/fail_probe; echo 0 > $PM/probe_delay_ms; echo 0 > $PM/fn_probe_delay_ms
	echo "END_WAIT $(st) iomem=[$(iom)]"; teardown; report ;;
# ---- rt1b: region teardown while a function probes, and a second accelerator
#      (the Type3 bound to this driver) probes under the same host bridge
rt1b-*)	t=${case#rt1b-}; load; echo $FN1 > $DF/unbind; echo $FN2 > $DF/unbind
	echo "8086 0d93" > $D0/new_id 2>/dev/null; echo $T3 > $D0/unbind 2>/dev/null; dmesg -C
	echo 8000 > $PM/fn_probe_delay_ms; (echo $FN1 > $DF/bind) & b1=$!; sleep 1
	case $t in memdev) (echo $MD > /sys/bus/cxl/drivers/cxl_mem/unbind) & u=$! ;; acpi) (echo $AD > $ACPI/unbind) & u=$! ;; esac
	sleep 1; echo 0 > $PM/fn_probe_delay_ms
	(echo $T3 > /sys/bus/pci/drivers_probe) & p1=$!
	sleep 2; al() { kill -0 $1 2>/dev/null && echo running || echo done; }
	echo "AFTER_2S teardown=$(al $u) accel1_probe=$(al $p1) fn1_bind=$(al $b1)"
	wait $u $p1 $b1; echo "STATE $(st) t3=$(drv $T3) iomem=[$(iom)]"
	dmesg | grep -E "probe of $T3|$T3.*devm_cxl_probe_mem|no region" | sed -E 's/^\[ *[0-9.]+\] //' | cut -c1-130 | sed 's/^/DMESG /'
	teardown; report ;;
# ---- mpf-deadlock: fn.1 holds its probe open while the trigger removes the region
dl-*)	t=${case#dl-}; load; echo $FN1 > $DF/unbind; echo $FN2 > $DF/unbind; dmesg -C
	echo 4000 > $PM/fn_probe_delay_ms; (echo $FN1 > $DF/bind) & b1=$!; sleep 1
	case $t in pf0) (echo $PF0 > $D0/unbind) & u=$! ;; endpoint) (echo $EP > /sys/bus/cxl/drivers/cxl_port/unbind) & u=$! ;; region) (echo $RG > /sys/bus/cxl/drivers/cxl_region/unbind) & u=$! ;; esac
	sleep 0.5; echo 0 > $PM/fn_probe_delay_ms; (echo $FN2 > /sys/bus/pci/drivers_probe) & b2=$!
	for i in $(seq 60); do kill -0 $u 2>/dev/null || kill -0 $b1 2>/dev/null || kill -0 $b2 2>/dev/null || break; sleep 0.5; done
	al() { kill -0 $1 2>/dev/null && echo running || echo done; }
	echo "AFTER trigger=$(al $u) fn1_bind=$(al $b1) fn2_bind=$(al $b2) $(st)"; teardown; report ;;
# ---- rt-i1: rebind PF0 while its old region is defunct (fn.1 still a user)
i1)	load; echo $FN1 > $DF/unbind; echo $FN2 > $DF/unbind; dmesg -C
	echo 10000 > $PM/fn_probe_delay_ms; (echo $FN1 > $DF/bind) & b=$!; sleep 1
	echo $PF0 > $D0/unbind; echo "PF0_UNBIND rc=$?"; sleep 1; echo "DEFUNCT iomem=[$(iom)]"
	echo 0 > $PM/fn_probe_delay_ms; echo $PF0 > $D0/bind; echo "PF0_REBIND rc=$?"; sleep 1
	echo "AFTER_REBIND pf0=$(drv $PF0) regions=[$(regions)] iomem=[$(iom)]"
	wait $b; sleep 3; echo 1 > /sys/bus/cxl/flush
	echo "AFTER_FN_GONE $(st) iomem=[$(iom)]"; teardown; report ;;
# ---- rt-pf0-rebind: PF0 rebinds while a function's async detach still runs
pf0rebind) load fn_remove_delay_ms=3000; echo $FN2 > $DF/unbind; dmesg -C
	echo $PF0 > $D0/unbind; echo "UNBIND rc=$?"; echo $PF0 > $D0/bind; echo "BIND rc=$?"
	echo "AFTER_BIND $(st) regions=[$(regions)] iomem=[$(iom)]"; sleep 5
	echo "AFTER_FN_DETACH $(st) iomem=[$(iom)]"; teardown; report ;;
# ---- F4: delete_region races cxl_memdev_attach_region() in PF0's probe
#      (scratch cxl_core build only; SKIP=1 bypasses the liveness check)
attachrace) load; for d in $FN1 $FN2; do echo $d > $DF/unbind; done; echo $PF0 > $D0/unbind; dmesg -C
	M=/sys/module/cxl_core/parameters; echo 3000 > $M/test_attach_delay_ms
	[ "$SKIP" = 1 ] && echo Y > $M/test_skip_attach_live
	(echo $PF0 > $D0/bind 2>/dev/null; echo "BIND rc=$?") & b=$!
	for i in $(seq 60); do dmesg | grep -q "attach: sleeping" && break; sleep 0.1; done
	RG=$(ls $B | grep '^region' | head -1); RD=$(basename $(readlink -f $B/$RG/..))
	echo "DELETING $RG in $RD"; echo $RG > $B/$RD/delete_region; echo "DELETE rc=$?"
	wait $b; echo 0 > $M/test_attach_delay_ms; echo N > $M/test_skip_attach_live; sleep 1
	echo "AFTER pf0=$(drv $PF0) regions=[$(regions)] iomem=[$(iom)]"
	dmesg | grep -E "attach: sleeping|probe of $PF0|devm_cxl_probe_mem" | sed 's/^/DMESG /'
	teardown; report ;;
*)	echo "unknown case $case"; exit 1 ;;
esac
