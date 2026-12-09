# sourced: find the region of the memdev under $D
MEM=$(basename "$(ls -d "$D"/mem* | head -1)")
REG=""
for t in /sys/bus/cxl/devices/region*/target*; do
	dec=$(cat "$t" 2>/dev/null)
	[ -n "$dec" ] || continue
	port=$(dirname "$(readlink -f /sys/bus/cxl/devices/"$dec")")
	[ "$(basename "$(readlink -f "$port"/uport)")" = "$MEM" ] &&
		REG=$(basename "$(dirname "$t")")
done
[ -n "$REG" ] || { echo "no region for $MEM"; exit 1; }
R=/sys/bus/cxl/devices/$REG
