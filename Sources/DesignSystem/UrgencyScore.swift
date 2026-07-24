import SwiftUI

/// The engage-row urgency readout (DO-98): the score in mono/tabular digits
/// on a heat-tinted bar, so the ranking's magnitude is legible at a glance
/// without opening the full ``UrgencyLedger`` (a later ticket, P10). Per
/// README.md's content rule, the score itself is always the precise number —
/// "a score is '24.4', never 'high'" — with only the *bar's* color carrying
/// the heat, matching the ledger's rule that only the running total takes a
/// heat color (see ``DesignTokens/Color/ledgerAdd``).
public struct UrgencyScore: View {
  private let score: Double
  private let heat: UrgencyHeat

  /// The primary initializer: caller supplies both the score to display and
  /// the heat bucket it falls in. Keeping these separate (rather than
  /// deriving heat from score internally) is deliberate — the score→heat
  /// mapping depends on the user's tuned coefficients (PRD §8.3), which this
  /// presentation-only module has no business owning.
  public init(score: Double, heat: UrgencyHeat) {
    self.score = score
    self.heat = heat
  }

  /// A convenience for call sites with no coefficient-aware bucketing of
  /// their own yet — buckets via ``UrgencyHeat/init(provisionalScore:)``. See
  /// that initializer's doc comment: this is a stand-in default, not a tuned
  /// threshold.
  public init(provisionalScore score: Double) {
    self.init(score: score, heat: UrgencyHeat(provisionalScore: score))
  }

  public var body: some View {
    Text(score, format: Self.scoreFormat).font(
      DesignTokens.Typography.mono(DesignTokens.Typography.textXs, weight: .medium)
    ).monospacedDigit().foregroundStyle(heat.color).padding(
      .horizontal,
      DesignTokens.Spacing.space2
    ).padding(.vertical, DesignTokens.Spacing.space0Point5).background(
      heat.color.opacity(0.12),
      in: RoundedRectangle(cornerRadius: DesignTokens.Radius.sm)
    )
  }

  /// One decimal place, no grouping separator — "24.4", never "24,4" or a
  /// rounded-away "24". Locale is pinned to `en_US_POSIX` rather than left to
  /// the ambient locale: `.grouping(.never)` only suppresses the thousands
  /// separator, not the decimal point, so without a pinned locale a
  /// comma-decimal locale (fr_FR, de_DE, …) would render "24,4" and break
  /// this promise.
  // `internal`, not `private`, so DesignSystemTests can pin the exact
  // formatted string against a locale-dependent regression.
  static let scoreFormat = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
    .grouping(.never).locale(Locale(identifier: "en_US_POSIX"))
}

#Preview("UrgencyScore") {
  HStack(spacing: 12) {
    ForEach(UrgencyHeat.allCases, id: \.self) { heat in UrgencyScore(score: 24.4, heat: heat) }
  }.padding()
}
