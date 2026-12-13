#!/bin/bash
ID=$(~/Developer/Redline/.audit/windowinfo | head -1 | cut -d'|' -f1)
screencapture -l"$ID" -x ~/Developer/Redline/.audit/"$1"
echo "saved $1"
