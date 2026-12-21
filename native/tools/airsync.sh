#!/bin/bash
# Copy the built player to its own folder on the Air, ~/RE-CARROTS/build/lab/<name>; the other labs there are not touched.
# A save already in that folder's home/ stays (put one there the first time: it is a copy, never the real one).
#   native/tools/airsync.sh upd && LAB=build/lab/upd native/air.sh --nosync <label> SCRIPT=update SECONDS_LIMIT=50
set -eu
cd "$(dirname "$0")/../.."; name=${1:?name}; dest=RE-CARROTS/build/lab/$name
ssh air "mkdir -p $dest/build/macplayer $dest/native; [ -d $dest/build/macplayer/UnityPlayer.app ] || cp -cRp RE-CARROTS/build/macplayer/UnityPlayer.app $dest/build/macplayer/"   # a base for rsync's delta
rsync -az --delete --exclude /home --exclude /obj --exclude /src --exclude /stock --exclude /air --exclude '*.dSYM' --exclude '*.png' --exclude '*.tsv' --exclude player.log build/macplayer/ "air:$dest/build/macplayer/"
rsync -a --exclude /build native/ "air:$dest/native/"
