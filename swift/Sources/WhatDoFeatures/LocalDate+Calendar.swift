import Foundation
import WhatDoCore

// The edge where a LocalDate meets the Mac's clock and date pickers, kept out of WhatDoCore so it needs no
// Foundation.
extension LocalDate {
  /// The day `date` falls on in `calendar`'s time zone, for a day the user picked.
  public init(_ date: Date, in calendar: Calendar) {
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    self.init(year: components.year!, month: components.month!, day: components.day!)
  }

  /// The start of this day in `calendar`'s time zone.
  public func date(in calendar: Calendar) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day))!
  }
}
