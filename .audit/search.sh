#!/bin/bash
osascript <<APPLESCRIPT
tell application "System Events"
  tell process "Redline"
    set frontmost to true
    set value of text field 1 of group 2 of splitter group 1 of group 1 of window 1 to "$1"
  end tell
end tell
APPLESCRIPT
