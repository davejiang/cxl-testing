# TEST ONLY: CXL reset v18 reproducers in QEMU

These reproduce four races in "[PATCH v18 00/19] PCI/CXL: Add CXL reset
support for Type 2 devices"
(<20261205041453.3946529-1-smadhavan@nvidia.com>) on two QEMU cxl-type2
devices. Each test has a control run, and the outputs are in `results/`.

| # | Race | Script | Device | Boot |
|---|---|---|---|---|
| 1 | cxl_mem unbind inside the reset; the restore turns HDM decode and CXL.mem back on | `t2-unbind-window.sh` | 36:00.0 | A |
| 2 | cxl_mem bind (endpoint probe) inside the reset; the restore drops the decoder | `t3-rebind-window.sh` | c0:00.0 | B |
| 3 | Region decommit after prepare, before `regs_offline`, then an aborted reset | `t3-offline-gap.sh` | 36:00.0 | B |
| 4 | Region commit after `cxl_reset_hdm_unmark()`, before the IOMMU is restored | `t3-unmark-window.sh` | 36:00.0 | B |

## Kernel

v18 plus `kernel/0001-TEST-ONLY-PCI-CXL-widen-the-CXL-reset-windows.patch`.
It adds `pci_cxl_test.*` parameters, all off by default:

| Parameter | Effect |
|---|---|
| `window_delay_ms` | Sleep at the start of the restore, before the region lock |
| `offline_delay_ms` | Sleep after prepare, with `reset_pending` set and `regs_offline` clear |
| `force_abort` | Fail the cache prepare with -EIO after that sleep |
| `unmark_delay_ms` | Sleep after `cxl_reset_hdm_unmark()` |

Merge `config.fragment` into the config. Without
`CONFIG_CXL_REGION_INVALIDATION_TEST=y`, an x86 guest can't run either
reset.

Build the test driver against the kernel build directory:

    make -C <kernel build dir> M=$PWD/driver modules

The driver binds both cxl-type2 devices. By default it attaches the
firmware-committed region with `devm_cxl_probe_mem()`. With `classdev=1`, it
adds the memdev without `@attach`, so the region isn't
`CXL_REGION_F_LOCK` and userspace can commit and decommit it. It has no PCI
reset handlers.

## QEMU

QEMU f71afb409a87, then "[RFC 00/18] hw/cxl: Add a CXL Type-2 device"
(<20261106035911.1280066-1-mhonap@nvidia.com>) in patch-number order, then
`qemu/0001-TEST-ONLY-hw-cxl-type2-knobs-for-kernel-CXL-reset-te.patch`.

The test patch runs the firmware decoder setup once, at machine start. As
posted, the RFC redoes that setup on every reset, so a bus reset gets its
decoder back without the kernel's restore. The patch also adds
`x-fw-no-lock`, which leaves the firmware decoder unlocked.

The wrappers add the topology to the QEMU command line you pass them. They
add `cxl=on` to a `q35,accel=kvm,...` machine argument. Set `QEMU_BIN` to
the patched `qemu-system-x86_64`.

| Wrapper | 36:00.0 (slot 0) | c0:00.0 (slot 2) |
|---|---|---|
| `qemu-type2x2-wrap.sh` (boot A) | locked decoder | locked decoder |
| `qemu-type2x2-nolock-wrap.sh` (boot B) | unlocked decoder | locked decoder |

Each device sits below its own pxb-cxl and CXL window, as the RFC requires.

## Guest

Copy `guest/*` and `cxl_type2_test.ko` to one directory in the guest. Run
everything as root from there. `hdm-regs2.py` reads HDM registers through
`resource0`, because lspci blocks while a reset holds the config lock.

### Boot A: race 1

    ./t2-kernel-enable.py 0000:36:00.0      # before the driver loads
    ./t2-baseline.sh 0000:36:00.0           # loads cxl_mem and the driver
    ./t2-unbind-window.sh 0000:36:00.0 inside

    # control
    rmmod cxl_type2_test
    ./t2-kernel-enable.py 0000:36:00.0
    insmod ./cxl_type2_test.ko
    ./t2-unbind-window.sh 0000:36:00.0 outside

    # CXL Reset: redo the three setup lines first
    METHOD=cxl_reset ./t2-unbind-window.sh 0000:36:00.0 inside

`t2-kernel-enable.py` clears HDM Global Control enable and DVSEC Mem_Enable.
Then the driver has to enable both, and it registers `disable_hdm()` and
`clear_mem_enable()`. With firmware-enabled state those actions aren't
registered, and an unbind changes nothing.

Expected: with the unbind outside the window, HDM enable=0 and Mem- after the
reset. Inside the window, HDM enable=1 and Mem+, with no driver bound.

### Boot B: races 2, 3 and 4

    modprobe -a cxl_acpi cxl_port cxl_mem
    insmod ./cxl_type2_test.ko classdev=1

    ./t3-unmark-window.sh 0000:36:00.0 cxl_reset          # race 4
    ./t3-offline-gap.sh 0000:36:00.0 cxl_reset inside     # race 3
    echo 1 > /sys/bus/cxl/devices/<region>/commit
    ./t3-offline-gap.sh 0000:36:00.0 cxl_reset outside    # race 3 control
    ./t3-rebind-window.sh 0000:c0:00.0 cxl_bus outside    # race 2 control
    ./t3-rebind-window.sh 0000:c0:00.0 cxl_bus inside     # race 2

Expected:

- **Race 2.** Bind outside: decoder0 is `0x700` (committed, locked) after
  the reset. Bind inside: decoder0 is `0x0`, and the reset still returns 0.
  The probe in the window reads the decoder while Memory Space is off. QEMU
  returns 0 there, and a real device returns all-ones, so on hardware the
  probe may fail instead.
- **Race 3.** Decommit before the reset: decoder0 is `0x0` after the abort.
  Decommit in the gap: decoder0 is `0x600` (committed) while the region
  shows `commit=0`.
- **Race 4.** The commit and kmem online succeed inside the window. This
  shows the ordering only. Nothing is reserved, because the region was
  uncommitted at prepare.

The control for race 2 unbinds the region driver before the reset. Otherwise
the dax claim on the range makes the reset fail with -EBUSY.
