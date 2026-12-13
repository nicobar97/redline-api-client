#!/bin/bash
# usage: clickrow.sh <accessibility label>  (matches name or description)
osascript <<APPLESCRIPT
tell application "System Events"
  tell process "Redline"
    set frontmost to true
    set elems to entire contents of window 1
    repeat with e in elems
      try
        if (class of e as string) is "button" then
          set lbl to ""
          try
            set lbl to name of e as string
          end try
          if lbl is "" or lbl is "missing value" then
            try
              set lbl to description of e as string
            end try
          end if
          if lbl is "$1" then
            click (contents of e)
            return "ok:$1"
          end if
        end if
      end try
    end repeat
    return "notfound:$1"
  end tell
end tell
APPLESCRIPT
