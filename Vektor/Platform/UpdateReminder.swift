import Foundation
import UserNotifications

/// Tracks the 7-day free-provisioning window and schedules local reminders to reinstall
/// the IPA.
///
/// The cycle starts when the app is installed (the bundle directory's creation date) and
/// is renewed when a new IPA replaces the app or when the user taps "Start a new 7-day
/// cycle". Two notifications are scheduled: one day before the window closes, and on the
/// last day. Any change is persisted so relaunches do not duplicate or lose reminders.
@MainActor
final class UpdateReminder: ObservableObject {
  static let shared = UpdateReminder()

  static let cycleLength: TimeInterval = 7 * 24 * 60 * 60

  @Published private(set) var daysRemaining: Int = 7
  @Published private(set) var isEnabled: Bool
  @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
  @Published private(set) var cycleStartedAt: Date

  private let center = UNUserNotificationCenter.current()
  private let defaults = UserDefaults.standard

  private let cycleKey = "vektor.update.cycleStart"
  private let enabledKey = "vektor.update.enabled"
  private let askedKey = "vektor.update.asked"
  private let soonIdentifier = "vektor.update.soon"
  private let expiryIdentifier = "vektor.update.expiry"

  private init() {
    isEnabled = defaults.object(forKey: enabledKey) as? Bool ?? true
    cycleStartedAt = defaults.object(forKey: cycleKey) as? Date ?? Date()
    if defaults.object(forKey: cycleKey) == nil {
      defaults.set(cycleStartedAt, forKey: cycleKey)
    }
    refreshDays()
  }

  /// Called once from the root view. Detects a fresh install, asks for notification
  /// permission the first time, and makes sure the reminders are still scheduled.
  func activate() async {
    await refreshAuthorization()
    detectNewInstall()

    if !defaults.bool(forKey: askedKey) {
      defaults.set(true, forKey: askedKey)
      if isEnabled {
        _ = await requestAuthorization()
      }
    }

    if isEnabled, authorizationStatus == .authorized || authorizationStatus == .provisional {
      scheduleNotifications()
    }
    refreshDays()
  }

  /// Refreshes the visible countdown without rescheduling.
  func refresh() {
    refreshDays()
    Task { await refreshAuthorization() }
  }

  func setEnabled(_ value: Bool) async {
    isEnabled = value
    defaults.set(value, forKey: enabledKey)

    if value {
      let granted = await requestAuthorization()
      if granted {
        scheduleNotifications()
      }
    } else {
      center.removePendingNotificationRequests(withIdentifiers: [soonIdentifier, expiryIdentifier])
    }
  }

  /// Restarts the seven-day window. Useful after re-signing the IPA, because the app
  /// data (and therefore the stored start date) can survive a reinstall.
  func renew() {
    cycleStartedAt = Date()
    defaults.set(cycleStartedAt, forKey: cycleKey)
    refreshDays()
    if isEnabled {
      scheduleNotifications()
    }
  }

  // MARK: - Install tracking

  private func detectNewInstall() {
    guard let installedAt = installDate(),
          installedAt.timeIntervalSince(cycleStartedAt) > 3600 else { return }
    cycleStartedAt = installedAt
    defaults.set(installedAt, forKey: cycleKey)
  }

  private func installDate() -> Date? {
    try? Bundle.main.bundleURL
      .resourceValues(forKeys: [.creationDateKey])
      .creationDate
  }

  private func refreshDays() {
    let elapsed = Date().timeIntervalSince(cycleStartedAt)
    let remaining = max(0, Self.cycleLength - elapsed)
    daysRemaining = Int(ceil(remaining / 86_400))
  }

  // MARK: - Authorization

  private func requestAuthorization() async -> Bool {
    let settings = await center.notificationSettings()
    switch settings.authorizationStatus {
    case .authorized, .provisional:
      authorizationStatus = settings.authorizationStatus
      return true
    case .denied:
      authorizationStatus = .denied
      return false
    default:
      do {
        let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        await refreshAuthorization()
        return granted
      } catch {
        await refreshAuthorization()
        return false
      }
    }
  }

  private func refreshAuthorization() async {
    authorizationStatus = await center.notificationSettings().authorizationStatus
  }

  // MARK: - Scheduling

  private func scheduleNotifications() {
    center.removePendingNotificationRequests(withIdentifiers: [soonIdentifier, expiryIdentifier])

    let expiry = cycleStartedAt.addingTimeInterval(Self.cycleLength)
    let soon = expiry.addingTimeInterval(-86_400)

    schedule(
      identifier: soonIdentifier,
      at: soon,
      title: "Пора обновить Vektor",
      body: "Бесплатная подпись истекает завтра. Переустановите IPA, чтобы Vektor продолжал работать."
    )
    schedule(
      identifier: expiryIdentifier,
      at: expiry,
      title: "Срок подписи Vektor истёк",
      body: "Переустановите IPA, чтобы снова открыть Vektor."
    )
  }

  private func schedule(identifier: String, at date: Date, title: String, body: String) {
    guard date.timeIntervalSinceNow > 60 else { return }

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default

    let trigger = UNTimeIntervalNotificationTrigger(
      timeInterval: date.timeIntervalSinceNow,
      repeats: false
    )
    center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
  }
}
