// Posts a real mouse drag, which the iOS Simulator turns into a touch drag. cliclick's drags don't reach it.
// Build once: swiftc -O drag.swift -o /tmp/drag
// Usage: /tmp/drag x1 y1 x2 y2 [steps=20] [keepPressed=0|1] [pressMs=30]   (screen points)
//   Swipe a list row:        /tmp/drag 580 275 680 275
//   Long-press, then drag:   /tmp/drag 621 277 621 405 30 0 450
//   keepPressed=1 leaves the button down so a capture shows the gesture mid-way; release with `/tmp/drag up X Y`.
import CoreGraphics
import Foundation

func post(_ type: CGEventType, _ x: Double, _ y: Double) {
  CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)!
    .post(tap: .cghidEventTap)
}

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "up" {
  post(.leftMouseUp, Double(args[1])!, Double(args[2])!)
  exit(0)
}
let a = args.map { Double($0)! }
let (x1, y1, x2, y2) = (a[0], a[1], a[2], a[3])
let steps = max(1, a.count > 4 ? Int(a[4]) : 20)
let keepPressed = a.count > 5 && a[5] == 1
let press = useconds_t((a.count > 6 ? a[6] : 30) * 1000)

post(.mouseMoved, x1, y1)
usleep(50_000)
post(.leftMouseDown, x1, y1)
usleep(press)
for i in 1...steps {
  let t = Double(i) / Double(steps)
  post(.leftMouseDragged, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t)
  usleep(press > 30_000 ? 40_000 : 12_000)
}
if !keepPressed {
  usleep(300_000)
  post(.leftMouseUp, x2, y2)
}
