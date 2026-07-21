/// The design handoff's token set, namespaced so every value is discoverable
/// under one root (`DesignTokens.Color.accent`, `DesignTokens.Spacing.gutter`,
/// `DesignTokens.Radius.md`, `DesignTokens.Typography.body`) instead of
/// scattered top-level globals that would collide with SwiftUI's own vended
/// names (`Color`, `Font`, …).
///
/// A caseless enum, not a struct: it exists purely as a namespace and is never
/// instantiated. Each nested namespace lives in its own file (`DesignColor.swift`,
/// `DesignTypography.swift`, `DesignSpacing.swift`, `DesignRadius.swift`),
/// mirroring the handoff's own `tokens/*.css` one-file-per-concern layout.
public enum DesignTokens {}
