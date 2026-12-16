#!/bin/bash
# MAC_HOOK: does the same hand movement always turn the camera by the same angle? Needs ask.dylib (ASK=ask.txt). Prints one line per movement.
pid=$1; yaw(){ sleep .7; grep '^look' "$ASK" | tail -1 | awk -F'\t' '{print $4,$6}'; }
turn(){ local n="$1"; shift; a=$(yaw); "$@"; b=$(yaw); echo "$n | $a -> $b" | awk -F'[| >]+' '{printf "%s\n",$0}' >>look.txt; python3 -I -c "
a='$a'.split();b='$b'.split();print('%-44s yaw %+.3f  pitch %+.3f'%('$n',float(b[0])-float(a[0]),float(b[1])-float(a[1])))"; }
grep '^look' "$ASK" | tail -1
turn '600 counts, 1 each, 1000 Hz' ./hand $pid 600 1 0 1000
turn '600 counts, 10 each, 125 Hz' ./hand $pid 60 10 0 125
turn '600 counts, 100 each, 30 Hz' ./hand $pid 6 100 0 30
stalled(){ ./hand $pid 600 1 0 1000 & sleep .1; kill -STOP $pid; sleep .3; kill -CONT $pid; wait; }
turn '600 counts while the game is frozen 0.3 s' stalled
turn '-2400 counts, 4 each, 1000 Hz' ./hand $pid 600 -4 0 1000
turn 'vertical 200 counts, 1 each, 1000 Hz' ./hand $pid 200 0 1 1000
turn 'vertical -200 counts, 1 each, 1000 Hz' ./hand $pid 200 0 -1 1000
