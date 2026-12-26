import SwiftUI

#if canImport(AppKit)
  import AppKit
#else
  import UIKit
#endif

/// The web app's colors (src/ui/styles.css :root), each with its light and dark value, for every Apple app.
/// Keep the two in step: a change to one of the CSS variables changes the color of the same name here.
public enum Palette {
  public static let bg = Color(light: 0xfaf9f6, dark: 0x151614)
  public static let surface = Color(light: 0xffffff, dark: 0x1e1f1d)
  public static let surfaceMuted = Color(light: 0xf1efea, dark: 0x262825)
  public static let text = Color(light: 0x1d1d1b, dark: 0xecebe6)
  public static let textMuted = Color(light: 0x6b6a66, dark: 0x9a9993)
  public static let border = Color(light: 0xe3e0d9, dark: 0x33352f)
  public static let accent = Color(light: 0x1f6f5c, dark: 0x4fb397)
  public static let accentText = Color(light: 0xffffff, dark: 0x0d1f1a)
  /// The warm amber behind what wants a look: warnings, counts, prompts.
  public static let review = Color(light: 0xfff6e0, dark: 0x2a2617)
  public static let reviewBorder = Color(light: 0xf0d999, dark: 0x4d4425)
  public static let danger = Color(light: 0xb4372f, dark: 0xe0756b)

  // The signs' colors. Each reads as caption text, at 4.5:1 or more, on a list row and on a tint of itself.
  /// Something that wants a look now: left from earlier, due, put off.
  public static let attention = Color(light: 0x9a4a00, dark: 0xffb35c)
  public static let ahead = Color(light: 0x1f5fb8, dark: 0x8ab8ff)
  public static let backlog = Color(light: 0x7a3fb0, dark: 0xcfa6ff)
  /// The rust of the journal's priority star, for the day's three.
  public static let star = Color(light: 0xb03a0a, dark: 0xff8f66)

  /// Fills the system draws white on in both appearances, such as swipe actions and a Mac's selected segment, so
  /// they stay dark where the colors above turn light.
  public enum Fill {
    /// AccentColor in the asset catalog is the same color; keep the two in step.
    public static let accent = Color(light: 0x1f6f5c, dark: 0x2b7f6a)
    public static let ahead = Color(light: 0x1f5fb8, dark: 0x1f5fb8)
    public static let today = Color(light: 0x8a6400, dark: 0x8a6400)
    public static let backlog = Color(light: 0x7a3fb0, dark: 0x7a3fb0)
    public static let attention = Color(light: 0x9a4a00, dark: 0x9a4a00)
    public static let neutral = Color(light: 0x636366, dark: 0x636366)
    public static let danger = Color(light: 0xb4372f, dark: 0xb4372f)
  }
}

extension Color {
  init(light: UInt32, dark: UInt32) {
    #if canImport(AppKit)
      self.init(
        nsColor: NSColor(name: nil) { appearance in
          .init(rgb: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    #else
      self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .init(rgb: dark) : .init(rgb: light) })
    #endif
  }
}

#if canImport(AppKit)
  extension NSColor {
    fileprivate convenience init(rgb: UInt32) {
      self.init(
        srgbRed: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255,
        blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
  }
#else
  extension UIColor {
    fileprivate convenience init(rgb: UInt32) {
      self.init(
        red: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255,
        blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
  }
#endif

/// A text button in the text color. The accent is kept for the next thing to do, so a link doesn't compete with it;
/// the system link style draws in the system's blue.
public struct TextLinkButtonStyle: ButtonStyle {
  public func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(Palette.text).underline().opacity(configuration.isPressed ? 0.6 : 1)
  }
}

extension ButtonStyle where Self == TextLinkButtonStyle {
  public static var textLink: Self { .init() }
}
