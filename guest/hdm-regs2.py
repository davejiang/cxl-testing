#!/usr/bin/env python3
# Print HDM Decoder Global Control and decoder 0 Control of a CXL device.
# Find the component register block through the Register Locator DVSEC,
# then read it through sysfs resourceN with 32-bit loads.
# Usage: hdm-regs2.py <bdf>
import ctypes, mmap, os, struct, sys

bdf = sys.argv[1]
dev = f'/sys/bus/pci/devices/{bdf}'
cfg = open(f'{dev}/config', 'rb').read()
rd_cfg = lambda off: struct.unpack_from('<I', cfg, off)[0]

bar = blk = None
off = 0x100
while off and off + 8 <= len(cfg):
    hdr = rd_cfg(off)
    if hdr & 0xffff == 0x23:                       # DVSEC
        h1, h2 = rd_cfg(off + 4), rd_cfg(off + 8)
        if h1 & 0xffff == 0x1e98 and h2 & 0xffff == 0x8:   # Register Locator
            length = (h1 >> 20) & 0xfff
            for e in range(off + 0xc, off + length, 8):
                lo, hi = rd_cfg(e), rd_cfg(e + 4)
                if (lo >> 8) & 0xff == 1:              # component registers
                    bar, blk = lo & 0x7, (hi << 32) | (lo & 0xffff0000)
    off = hdr >> 20
if bar is None:
    sys.exit(f'{bdf}: no component register block')

fd = os.open(f'{dev}/resource{bar}', os.O_RDWR | os.O_SYNC)
mm = mmap.mmap(fd, os.fstat(fd).st_size, mmap.MAP_SHARED,
               mmap.PROT_READ | mmap.PROT_WRITE)
base = ctypes.addressof(ctypes.c_char.from_buffer(mm))
rd = lambda o: ctypes.c_uint32.from_address(base + o).value
cm = blk + 0x1000
hdm = None
for i in range(1, ((rd(cm) >> 24) & 0xff) + 1):
    h = rd(cm + 4 * i)
    if h & 0xffff == 0x5:
        hdm = cm + (h >> 20)
if hdm is None:
    sys.exit(f'{bdf}: no HDM decoder capability (CM hdr {rd(cm):#x})')
g, d0 = rd(hdm + 0x4), rd(hdm + 0x20)
print(f'{bdf}: HDM global ctrl {g:#010x} (enable={(g >> 1) & 1}), decoder0 ctrl '
      f'{d0:#010x} (committed={(d0 >> 10) & 1}, locked={(d0 >> 8) & 1})')
