# MAC_HOOK: where the CPU time and the memory of the running game go
sample "$1" 5 1 -mayDie -file sample.txt >/dev/null 2>&1
footprint -w "$1" > footprint.txt 2>&1 || footprint "$1" >footprint.txt
vmmap -w "$1" > vmmap.txt 2>/dev/null
heap "$1" > heap.txt 2>/dev/null
ps -M "$1" | head -60 > threads.txt
