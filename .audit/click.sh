#!/bin/bash
# usage: click.sh <ax-class> <label>  (matches description or name)
osascript <<APPLESCRIPT
tell application "System Events"
  tell process "Redline"
    set frontmost to true
    set elems to entire contents of window 1
    repeat with e in elems
      try
        if (class of e as string) is "$1" then
          set lbl to ""
          try
            set lbl to description of e as string
          end try
          if lbl is "" then
            try
              set lbl to name of e as string
            end try
          end if
          if lbl is "$2" then
            click (contents of e)
            return "ok:$2"
          end if
        end if
      end try
    end repeat
    return "notfound:$2"
  end tell
end tell
APPLESCRIPT
