#!/usr/bin/env python3
# TEST ONLY: make a firmware-set-up Type 2 device look like the kernel must
# enable it. Clears HDM Decoder Global Control enable (MMIO) and CXL DVSEC
# Control Mem_Enable (config), so cxl_hdm_decode_init() registers
# disable_hdm() and clear_mem_enable(). Run with no driver bound.
# Usage: t2-kernel-enable.py <bdf>
import ctypes, mmap, os, struct, sys

bdf = sys.argv[1]
dev = f'/sys/bus/pci/devices/{bdf}'
cfgf = os.open(f'{dev}/config', os.O_RDWR)
cfg = os.pread(cfgf, 4096, 0)
rd_cfg = lambda off: struct.unpack_from('<I', cfg, off)[0]

bar = blk = dvsec = None
off = 0x100
while off and off + 8 <= len(cfg):
    hdr = rd_cfg(off)
    if hdr & 0xffff == 0x23:
        h1, h2 = rd_cfg(off + 4), rd_cfg(off + 8)
        if h1 & 0xffff == 0x1e98 and h2 & 0xffff == 0x0:   # CXL Device DVSEC
            dvsec = off
        if h1 & 0xffff == 0x1e98 and h2 & 0xffff == 0x8:   # Register Locator
            length = (h1 >> 20) & 0xfff
            for e in range(off + 0xc, off + length, 8):
                lo, hi = rd_cfg(e), rd_cfg(e + 4)
                if (lo >> 8) & 0xff == 1:
                    bar, blk = lo & 0x7, (hi << 32) | (lo & 0xffff0000)
    off = hdr >> 20

ctrl = struct.unpack_from('<H', cfg, dvsec + 0xc)[0]
os.pwrite(cfgf, struct.pack('<H', ctrl & ~0x4), dvsec + 0xc)     # Mem_Enable

fd = os.open(f'{dev}/resource{bar}', os.O_RDWR | os.O_SYNC)
mm = mmap.mmap(fd, os.fstat(fd).st_size, mmap.MAP_SHARED,
               mmap.PROT_READ | mmap.PROT_WRITE)
base = ctypes.addressof(ctypes.c_char.from_buffer(mm))
reg = lambda o: ctypes.c_uint32.from_address(base + o)
cm = blk + 0x1000
for i in range(1, ((reg(cm).value >> 24) & 0xff) + 1):
    h = reg(cm + 4 * i).value
    if h & 0xffff == 0x5:
        g = reg(cm + (h >> 20) + 0x4)
        old = g.value
        g.value = old & ~0x2                                      # HDM enable
        print(f'{bdf}: DVSEC ctrl {ctrl:#06x} -> {ctrl & ~0x4:#06x}, '
              f'HDM global ctrl {old:#x} -> {g.value:#x}')
