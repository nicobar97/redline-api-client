#!/bin/bash
# usage: shot2.sh <window-name-substring> <file>
ID=$(~/Developer/Redline/.audit/windowinfo | grep -i "$1" | head -1 | cut -d'|' -f1)
if [ -z "$ID" ]; then echo "no window matching $1"; exit 1; fi
screencapture -l"$ID" -x ~/Developer/Redline/.audit/"$2"
echo "saved $2"
