-- Opt-in desktop smoke test. Run with Spark and Chrome already open.
use framework "AppKit"
use framework "CoreGraphics"
use scripting additions

on frontID()
    return (current application's NSWorkspace's sharedWorkspace()'s frontmostApplication()'s bundleIdentifier()) as text
end frontID

on uptime()
    return (current application's NSProcessInfo's processInfo()'s systemUptime()) as real
end uptime

if not (application "Google Chrome" is running) then error "Open Chrome before the live test."
tell application "Google Chrome" to set oldIDs to id of windows
set sparkID to "com.johnzhang.launcher"
if my frontID() is sparkID then error "Close the Spark panel before testing."
tell application "System Events"
    if not (exists process "Spark") then error "Spark is not running."
    key code 37 using {control down, option down}
    delay 0.65
    if my frontID() is not sparkID then error "Spark did not receive focus."
    tell process "Spark"
        set inputField to value of attribute "AXFocusedUIElement"
        if role of inputField is not "AXTextField" then error "Expected a search field."
        if not (exists scroll area 1 of window 1) then error "Expected the search panel."
        -- Spark selects the last completed query when the panel is shown.
        if value of inputField is not "" then
            if value of attribute "AXSelectedText" of inputField is not value of inputField then error "Search is being edited."
        end if
        if my frontID() is not sparkID then error "Focus changed."
        keystroke "ggi test"
        delay 0.3
        if my frontID() is not sparkID or value of inputField is not "ggi test" then error "Input changed."
        key code 36
    end tell
end tell

set started to my uptime()
set focusedAt to missing value
set lostAt to missing value
set inputAt to missing value
repeat 40 times
    delay 0.25
    set elapsed to (my uptime()) - started
    -- Only use idle times. Never capture the key or click contents.
    repeat with kind in {1, 3, 10, 12, 25}
        set secondsIdle to (current application's CGEventSourceSecondsSinceLastEventType(0, (kind as integer))) as real
        if inputAt is missing value and secondsIdle < elapsed - 0.1 then set inputAt to elapsed - secondsIdle
    end repeat
    if my frontID() is "com.google.Chrome" then
        if focusedAt is missing value then set focusedAt to elapsed
    else if focusedAt is not missing value and lostAt is missing value then
        set lostAt to elapsed
    end if
end repeat

tell application "System Events" to set stillRunning to exists process "Spark"
if not stillRunning then error "Spark exited during the test."
tell application "Google Chrome"
    set created to {}
    repeat with w in windows
        if oldIDs does not contain (id of w) then set end of created to id of w
    end repeat
    if (count of created) is not 1 then error "Expected exactly one new Chrome window."
    set targetID to item 1 of created
    set win to window id targetID
    if (mode of win) is not "incognito" then error "Expected Incognito."
    if (count of tabs of win) is not 1 then error "Test window changed."
    set page to active tab of win
    set address to URL of page
    set expected to "https://www.google.com/search?q=test"
    if address is not expected and address does not start with (expected & "&") then error "Unexpected search URL."
    if (loading of page) or title of page does not contain "test" then error "Search page did not load."
    if inputAt is missing value then close win
end tell
log "PASS: Spark stayed running and opened one Incognito window with the test search."
if inputAt is not missing value then
    log "Desktop input at " & inputAt & " seconds. Left the test window open."
    if lostAt is not missing value then log "First focus loss at " & lostAt & " seconds."
    error "Inconclusive focus check due to desktop interaction."
end if
if focusedAt is missing value or focusedAt > 3 then error "Chrome did not come to the front within three seconds."
if lostAt is not missing value then error "Chrome lost focus at " & lostAt & " seconds."
return "PASS: ggi test opened one Incognito result and stayed in Chrome during the 10-second observation."
