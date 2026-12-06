---
name: screenshotting-native-apps
description: Builds the WhatDo Mac and iPhone apps on a Mac satellite, runs them against a local whatdo-server with sample data, signs in, and takes screenshots. Use when checking or showing a change to the SwiftUI views under swift/Sources/WhatDo.
---

# Screenshotting the native apps

The apps only show their views after signing in to a server. So the flow is: start a local server, seed it, build the app, sign in through the OAuth sheet by driving the GUI, then capture. Every command below runs in `mac_shell`, from the repository root unless it `cd`s.

## 1. Mac satellite, server and project

Start the Mac with `mac_sidecar` `start` (the default image, macos-27, works). Then:

```sh
cd swift/Server && (swift build -c debug > /tmp/server.log 2>&1 &); cd .. && mise install && mise exec -- tuist install && mise exec -- tuist generate --no-open; brew install caddy cliclick
```

When `/tmp/server.log` ends with `Build complete!`, start the server and put Caddy in front of it. `/authorize` needs the `X-Forwarded-User` header that oauth2-proxy sets in production, and Caddy adds it here. Use `{hostport}`, not `{host}`: `{host}` drops the port and the app can't connect.

```sh
cd swift/Server && (WHATDO_ACCOUNT_USER=june PORT=3000 DB_SWIFT=/tmp/w.db HOST=127.0.0.1 .build/debug/whatdo-server > /tmp/srv.out 2>&1 &)
printf 'http://localhost:3001 {\n  reverse_proxy 127.0.0.1:3000 {\n    header_up X-Forwarded-User june\n    header_up Host {hostport}\n  }\n}\n' > /tmp/Caddyfile
(caddy run --config /tmp/Caddyfile --adapter caddyfile > /tmp/caddy.log 2>&1 &); sleep 3
curl -s localhost:3001/api/v1/hello   # {"protocol":1}
python3 .agents/skills/screenshotting-native-apps/scripts/seed.py
```

`scripts/seed.py` signs in through the same OAuth endpoints and adds tasks through the MCP tools. It creates five Today tasks (the first is "Get rid of old cat tree" @home, so it is on the Now card), three Inbox tasks, one task two days out, and two routines. Edit it to get the state you need. Run it once per fresh database. To start over, stop the server, delete `/tmp/w.db*`, restart and seed it, then sign both apps in again. On the iPhone, also run `xcrun simctl keychain booted reset`: the keychain survives an uninstall, and an old session makes sign-in silently fail. Once all three of today's tasks are done, Today shows only "Your three are done." and none of the open tasks, so don't use up the seeded tasks while testing.

## 2. Build

```sh
cd swift
xcodebuild -workspace WhatDo.xcworkspace -scheme WhatDo -destination 'platform=macOS' -derivedDataPath /tmp/dd CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM= build 2>&1 | grep -E "error:|BUILD"
xcodebuild -workspace WhatDo.xcworkspace -scheme WhatDoPhone -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -derivedDataPath /tmp/dd build 2>&1 | grep -E "error:|BUILD"
```

Replace `build` with `test` to run the tests on either platform.

## 3. Driving the GUI

- **Click coordinates are points, and the screen is 1280×800 points.** `screencapture` saves 2000 px wide, a 1.5625 scale, so pixel positions read off a capture are wrong for clicking. Resize a capture to point size first, then read the click positions straight off it: `screencapture -x /tmp/s.png && sips -Z 1280 /tmp/s.png --out /tmp/s-pt.png`, then `mac_read_file /tmp/s-pt.png`.
- Click with `cliclick c:X,Y`. Type with System Events: `osascript -e 'tell application "System Events" to keystroke "a" using command down' -e 'tell application "System Events" to keystroke "http://localhost:3001"' -e 'tell application "System Events" to key code 36'` (36 is Return, 49 is Space).
- Activate the app before clicking it: `osascript -e 'tell application "Simulator" to activate'`.
- Clicks on Mac system dialogs often register only as a hover. Press the key instead: Return for the default button, Space for a focused one.
- **Swipes and drags in the Simulator need `scripts/drag.swift`.** cliclick's drag events never reach it. Build the script once (`swiftc -O .agents/skills/screenshotting-native-apps/scripts/drag.swift -o /tmp/drag`). It posts real mouse drags, which the Simulator turns into touches; its header lists the arguments. A plain drag is a swipe. To reorder a list row (`onMove`), press about 700 ms, then move in about 12 steps: `/tmp/drag 620 262 620 440 12 0 700`. Release inside the gap the list opens, not past the last row. The timing is fussy: if the context menu opens instead, the drag then picks a menu item, which can be Done, Backlog or Drop, so check the Undo bar after each try. To capture a gesture mid-way, keep the button down, take the screenshot, then release with `/tmp/drag up X Y`.
- `.draggable`/`.dropDestination` drops never completed in the Simulator, even on code where they work on a device, so check those on a device. `onMove` reorders do complete. On the Mac app a quick `/tmp/drag … 30 0 300` reorders rows.

## 4. Mac app

1. `open /tmp/dd/Build/Products/Debug/WhatDo.app`, wait a few seconds, then type `http://localhost:3001` and Return as above.
2. "WhatDo Wants to Use localhost to Sign In": press Return. Clicking Continue only hovers it.
3. Safari opens "Connect to WhatDo" with Allow focused: press Space (key code 49).
4. Bring the window back and pin it: `osascript -e 'tell application "WhatDo" to activate' -e 'tell application "System Events" to tell process "WhatDo" to set position of window 1 to {190, 142}'`. The window is 900×472 points.
5. Move the pointer off the window so no tooltip shows (`cliclick m:500,700`), then capture the window: `screencapture -x -R 190,142,900,472 /tmp/mac.png`. `-R` takes points.

An ad-hoc rebuild gets a new signature, so macOS asks for the keychain password when the app relaunches. Clear the saved session and sign in again: `pkill -x WhatDo; pkill SecurityAgent; while security delete-generic-password -s com.junebash.whatdo >/dev/null 2>&1; do :; done`.

## 5. iPhone app

```sh
xcrun simctl boot "iPhone 17 Pro"
open "$(ls -d /Applications/Xcode*.app/Contents/Developer/Applications/Simulator.app | head -1)"   # open -a Simulator fails: the selected Xcode has none
xcrun simctl install booted /tmp/dd/Build/Products/Debug-iphonesimulator/WhatDo.app
xcrun simctl launch booted com.junebash.whatdo
```

Sign in by clicking the simulator window. These points match the default window position; take a point-sized capture to check them:

1. Activate Simulator, `cliclick c:640,460` on the server field, then type the address and Return. If Return doesn't submit, tap Sign In at `cliclick c:735,489`.
2. Continue on the sign-in alert: `cliclick c:689,465`.
3. Allow on the Connect to WhatDo page: `cliclick c:639,362`.

Capture the device itself, without the window: `xcrun simctl io booted screenshot /tmp/ios.png` (1206×2622). To view it, shrink it first: `sips -Z 1000 /tmp/ios.png --out /tmp/ios-small.png`.

After a rebuild: `xcrun simctl terminate booted com.junebash.whatdo; xcrun simctl install booted …; xcrun simctl launch booted com.junebash.whatdo`. The iPhone stays signed in.

## 6. Showing the result

Copy the captures to the orb with `mac_download` and `local_dir: ".amp/in/artifacts"`, then embed them in the reply. Check both platforms: a layout that fits the Mac window can wrap or squeeze on the iPhone's ~400-point width.
