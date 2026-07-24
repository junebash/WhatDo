// NotificationClient.swift
//
// The thin `UNUserNotificationCenter` wrapper — the system-I/O half of DO-24
// (see `NotificationScheduling.swift`'s module doc for the split). Structured
// exactly like `ApiClient`: a `Sendable` struct of function properties, a
// `.live()` implementation, and `DependencyKey`/`DependencyValues` wiring.
// Per this repo's "no seams for thin wrappers" rule, `testValue` is NOT an
// elaborate fake `UNUserNotificationCenter` — it fails loudly
// (`unimplemented`), the same choice `ApiClient.testValue` makes, because
// there is nothing about "call `UNUserNotificationCenter.current().add(...)`"
// worth re-implementing in a mock; a test that needs to observe scheduling
// decisions asserts against `NotificationPlanner`'s pure output instead.

import Dependencies
import Foundation
import UserNotifications

/// Every operation `NotificationScheduling`'s reactive glue needs from the OS
/// notification system, and nothing else — no read of authorization status
/// beyond "did requesting it complete," no delivered-notification handling
/// (DO-24 is scheduling only; tapping a delivered notification to jump to the
/// action is out of scope here).
public struct NotificationClient: Sendable {
  /// Ask the user for permission, if they haven't already answered. Swallows
  /// the granted/denied result and any error: DO-24's brief is explicit that
  /// this must be "non-blocking, deniable, no nagging" — the caller has
  /// nothing useful to do with a `false`/error besides not schedule (which
  /// `schedule` already does safely on its own: the OS silently drops an
  /// `add()` call from an unauthorized app rather than throwing something
  /// this layer would need to surface). Calling this when the user has
  /// already answered (granted, denied, or provisional) is a safe no-op —
  /// the system does not re-prompt.
  public var requestAuthorization: @Sendable () async -> Void

  /// The identifiers currently pending in the system, already filtered to
  /// ``NotificationPlanner/identifierPrefix`` — see that constant's doc for
  /// why the filter happens here rather than downstream.
  public var pendingIdentifiers: @Sendable () async -> Set<String>

  /// Schedule (or, for an identifier that's already pending, silently
  /// replace — see `NotificationScheduling.swift`'s module doc) every
  /// notification in `notifications`.
  public var schedule: @Sendable (_ notifications: [PlannedNotification]) async -> Void

  /// Cancel every pending notification named in `identifiers`. A no-op for
  /// any identifier that isn't currently pending.
  public var cancel: @Sendable (_ identifiers: Set<String>) async -> Void

  public init(
    requestAuthorization: @escaping @Sendable () async -> Void,
    pendingIdentifiers: @escaping @Sendable () async -> Set<String>,
    schedule: @escaping @Sendable ([PlannedNotification]) async -> Void,
    cancel: @escaping @Sendable (Set<String>) async -> Void
  ) {
    self.requestAuthorization = requestAuthorization
    self.pendingIdentifiers = pendingIdentifiers
    self.schedule = schedule
    self.cancel = cancel
  }
}

// MARK: - Live implementation

extension NotificationClient {
  /// A live client backed by `UNUserNotificationCenter.current()`, resolved
  /// fresh inside each closure (never captured as an eager default argument)
  /// so constructing this value — which only ever happens via `liveValue`,
  /// but keeping the discipline visible here matters for anyone copying this
  /// file's shape — never touches the real notification center at
  /// dependency-registration time, only when a call is actually made.
  public static func live() -> NotificationClient {
    NotificationClient(
      requestAuthorization: {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [
          .alert, .sound, .badge,
        ])
      },
      pendingIdentifiers: {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return Set(
          requests.map(\.identifier).filter { $0.hasPrefix(NotificationPlanner.identifierPrefix) }
        )
      },
      schedule: { notifications in
        let center = UNUserNotificationCenter.current()
        for notification in notifications {
          let content = UNMutableNotificationContent()
          content.title = notification.title
          content.body = notification.body
          // Time-interval, not calendar, trigger: the fire date is already a
          // concrete `Date` (never a recurring rule), so counting the
          // interval down avoids re-deriving calendar components/timezone
          // from it. Floored at 1 second — `UNTimeIntervalNotificationTrigger`
          // requires a positive interval, and `plan(actions:preferences:now:)`
          // already guarantees `fireDate > now` at the moment it was
          // computed, but scheduling itself is async and can land a moment
          // later.
          let interval = max(1, notification.fireDate.timeIntervalSinceNow)
          let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
          let request = UNNotificationRequest(
            identifier: notification.identifier,
            content: content,
            trigger: trigger
          )
          try? await center.add(request)
        }
      },
      cancel: { identifiers in
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(
          withIdentifiers: Array(identifiers)
        )
      }
    )
  }
}

// MARK: - Dependency registration

extension NotificationClient: DependencyKey {
  public static var liveValue: NotificationClient { .live() }

  /// Fails loudly if a test exercises the dependency without overriding
  /// it — see the file header for why there is no mock to fall back to
  /// instead.
  public static var testValue: NotificationClient {
    NotificationClient(
      requestAuthorization: unimplemented(
        "NotificationClient.requestAuthorization",
        placeholder: ()
      ),
      pendingIdentifiers: unimplemented("NotificationClient.pendingIdentifiers", placeholder: []),
      schedule: unimplemented("NotificationClient.schedule", placeholder: ()),
      cancel: unimplemented("NotificationClient.cancel", placeholder: ())
    )
  }
}

extension DependencyValues {
  public var notificationClient: NotificationClient {
    get { self[NotificationClient.self] }
    set { self[NotificationClient.self] = newValue }
  }
}
