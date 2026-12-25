import Foundation
import OpenDiffKit
import UIKit
import UserNotifications

@MainActor
final class MaintenanceNotificationScheduler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MaintenanceNotificationScheduler()

    private static let identifierPrefix = "opendiff.rule."
    private static let dedupeDefaultsPrefix = "opendiff.notif.odometer."
    private static let dueSoonLeadDays = 14

    private static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    private override init() {
        super.init()
        if Self.isRunningInAppBundle {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        guard Self.isRunningInAppBundle else {
            return .denied
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    @discardableResult
    func requestPermissionIfNeeded() async -> UNAuthorizationStatus {
        guard Self.isRunningInAppBundle else {
            return .denied
        }
        let current = await authorizationStatus()
        guard current == .notDetermined else {
            return current
        }

        _ = try? await UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .sound, .badge]
        )
        return await authorizationStatus()
    }

    func openSystemNotificationSettings() {
        guard Self.isRunningInAppBundle else { return }
        if let url = URL(string: UIApplication.openNotificationSettingsURLString)
            ?? URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    func syncScheduledReminders(
        for vehicles: [Vehicle],
        evaluationsByVehicle: [Int64: [MaintenanceEvaluation]]
    ) async {
        guard Self.isRunningInAppBundle else { return }

        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let staleDateIdentifiers = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(Self.identifierPrefix) && $0.contains(".date.") }
        if !staleDateIdentifiers.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: staleDateIdentifiers)
        }

        let status = await authorizationStatus()
        guard Self.isAuthorized(status) else {
            let allOwnedPending = pending
                .map(\.identifier)
                .filter { $0.hasPrefix(Self.identifierPrefix) }
            if !allOwnedPending.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: allOwnedPending)
            }
            return
        }

        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        for vehicle in vehicles {
            let evaluations = evaluationsByVehicle[vehicle.id] ?? []
            let vehicleTitle = Formatting.vehicleTitle(vehicle)
            for evaluation in evaluations {
                let rule = evaluation.rule
                guard rule.notificationsEnabled else {
                    clearDedupeState(vehicleId: vehicle.id, ruleId: rule.id)
                    continue
                }

                guard let dueDateStr = evaluation.dueDate,
                      let dueAt9AM = Self.localNineAmDate(fromIsoDate: dueDateStr, calendar: calendar) else {
                    continue
                }

                let resolvedLeadDays: Int
                if let clamped = try? effectiveReminderLeadDays(
                    rule: rule,
                    defaultLeadDays: Int64(Self.dueSoonLeadDays)
                ) {
                    resolvedLeadDays = max(0, Int(clamped))
                } else {
                    resolvedLeadDays = max(0, Int(rule.reminderLeadDays ?? Int64(Self.dueSoonLeadDays)))
                }

                let dueDisplay = Formatting.shortDisplayDate(fromIsoDate: dueDateStr)

                if resolvedLeadDays > 0,
                   let dueSoonAt9AM = calendar.date(
                       byAdding: .day,
                       value: -resolvedLeadDays,
                       to: dueAt9AM
                   ), dueSoonAt9AM > now {
                    let dueSoonBody = resolvedLeadDays == 1
                        ? "Due tomorrow (\(dueDisplay))."
                        : "Due soon on \(dueDisplay)."
                    let request = Self.makeCalendarRequest(
                        identifier: Self.dateIdentifier(ruleId: rule.id, kind: "due_soon"),
                        title: "\(vehicleTitle): \(rule.name)",
                        body: dueSoonBody,
                        fireDate: dueSoonAt9AM,
                        calendar: calendar,
                        userInfo: [
                            "vehicleId": vehicle.id,
                            "ruleId": rule.id,
                            "kind": "date_due_soon",
                        ]
                    )
                    try? await center.add(request)
                }

                if dueAt9AM > now {
                    let request = Self.makeCalendarRequest(
                        identifier: Self.dateIdentifier(ruleId: rule.id, kind: "due"),
                        title: "\(vehicleTitle): \(rule.name)",
                        body: "Scheduled maintenance is due today (\(dueDisplay)).",
                        fireDate: dueAt9AM,
                        calendar: calendar,
                        userInfo: [
                            "vehicleId": vehicle.id,
                            "ruleId": rule.id,
                            "kind": "date_due",
                        ]
                    )
                    try? await center.add(request)
                }
            }
        }
    }

    func evaluateAndNotifyOdometerTransitions(
        before: [Int64: [MaintenanceEvaluation]],
        after: [Int64: [MaintenanceEvaluation]],
        vehicles: [Vehicle]
    ) async {
        guard Self.isRunningInAppBundle else { return }

        let status = await authorizationStatus()
        guard Self.isAuthorized(status) else { return }

        let center = UNUserNotificationCenter.current()
        let vehiclesById = Dictionary(vehicles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for (vehicleId, afterEvaluations) in after {
            let beforeEvaluations = before[vehicleId] ?? []
            let beforeByRuleId = Dictionary(
                beforeEvaluations.map { ($0.rule.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let vehicleTitle = vehiclesById[vehicleId].map(Formatting.vehicleTitle) ?? "Vehicle #\(vehicleId)"

            for evaluation in afterEvaluations {
                let rule = evaluation.rule
                guard rule.notificationsEnabled else {
                    clearDedupeState(vehicleId: vehicleId, ruleId: rule.id)
                    continue
                }

                if evaluation.status == .ok || evaluation.status == .unknown {
                    clearDedupeState(vehicleId: vehicleId, ruleId: rule.id)
                    continue
                }

                guard evaluation.odometerRemaining != nil else {
                    continue
                }

                let previousStatus = beforeByRuleId[rule.id]?.status
                guard previousStatus != evaluation.status else {
                    continue
                }

                let statusTag: String
                let bodyText: String
                switch evaluation.status {
                case .overdue:
                    statusTag = "overdue"
                    if let remaining = evaluation.odometerRemaining {
                        bodyText = "Overdue by \(Formatting.odometerMagnitude(remaining))."
                    } else {
                        bodyText = "Maintenance is now overdue."
                    }
                case .dueSoon:
                    statusTag = "due_soon"
                    if let remaining = evaluation.odometerRemaining {
                        bodyText = "Due soon (\(Formatting.odometer(remaining)) remaining)."
                    } else {
                        bodyText = "Maintenance is due soon."
                    }
                case .ok, .unknown:
                    continue
                }

                let dedupeKey = Self.dedupeKey(vehicleId: vehicleId, ruleId: rule.id)
                let signature = Self.dedupeSignature(statusTag: statusTag, evaluation: evaluation)
                if UserDefaults.standard.string(forKey: dedupeKey) == signature {
                    continue
                }
                UserDefaults.standard.set(signature, forKey: dedupeKey)

                let content = UNMutableNotificationContent()
                content.title = "\(vehicleTitle): \(rule.name)"
                content.body = bodyText
                content.sound = .default
                content.userInfo = [
                    "vehicleId": vehicleId,
                    "ruleId": rule.id,
                    "kind": "odometer_\(statusTag)",
                ]

                let request = UNNotificationRequest(
                    identifier: Self.odometerIdentifier(ruleId: rule.id, statusTag: statusTag),
                    content: content,
                    trigger: nil
                )
                try? await center.add(request)
            }
        }
    }

    func cancelReminders(forRuleId ruleId: Int64, vehicleId: Int64? = nil) async {
        if let vehicleId {
            clearDedupeState(vehicleId: vehicleId, ruleId: ruleId)
        } else {
            let prefix = Self.dedupeDefaultsPrefix
            for key in UserDefaults.standard.dictionaryRepresentation().keys
            where key.hasPrefix(prefix) && key.hasSuffix(".\(ruleId)") {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        guard Self.isRunningInAppBundle else { return }

        let rulePrefix = "\(Self.identifierPrefix)\(ruleId)."
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let matchingPending = pending.map(\.identifier).filter { $0.hasPrefix(rulePrefix) }
        if !matchingPending.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: matchingPending)
        }

        let delivered = await center.deliveredNotifications()
        let matchingDelivered = delivered
            .map(\.request.identifier)
            .filter { $0.hasPrefix(rulePrefix) }
        if !matchingDelivered.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: matchingDelivered)
        }
    }

    func cancelReminders(forVehicleId vehicleId: Int64) async {
        let defaultsPrefix = "\(Self.dedupeDefaultsPrefix)\(vehicleId)."
        for key in UserDefaults.standard.dictionaryRepresentation().keys
        where key.hasPrefix(defaultsPrefix) {
            UserDefaults.standard.removeObject(forKey: key)
        }

        guard Self.isRunningInAppBundle else { return }

        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let matchingPending = pending.compactMap { request -> String? in
            if let requestVehicleId = request.content.userInfo["vehicleId"] as? Int64,
               requestVehicleId == vehicleId {
                return request.identifier
            }
            return nil
        }
        if !matchingPending.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: matchingPending)
        }

        let delivered = await center.deliveredNotifications()
        let matchingDelivered = delivered.compactMap { notification -> String? in
            if let requestVehicleId = notification.request.content.userInfo["vehicleId"] as? Int64,
               requestVehicleId == vehicleId {
                return notification.request.identifier
            }
            return nil
        }
        if !matchingDelivered.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: matchingDelivered)
        }
    }

    private func clearDedupeState(vehicleId: Int64, ruleId: Int64) {
        UserDefaults.standard.removeObject(forKey: Self.dedupeKey(vehicleId: vehicleId, ruleId: ruleId))
    }

    private static func isAuthorized(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }

    private static func dateIdentifier(ruleId: Int64, kind: String) -> String {
        "\(identifierPrefix)\(ruleId).date.\(kind)"
    }

    private static func odometerIdentifier(ruleId: Int64, statusTag: String) -> String {
        "\(identifierPrefix)\(ruleId).odometer.\(statusTag)"
    }

    private static func dedupeKey(vehicleId: Int64, ruleId: Int64) -> String {
        "\(dedupeDefaultsPrefix)\(vehicleId).\(ruleId)"
    }

    private static func dedupeSignature(
        statusTag: String,
        evaluation: MaintenanceEvaluation
    ) -> String {
        let lastOdom = evaluation.rule.lastCompletedOdometer.map(String.init) ?? "nil"
        let lastDate = evaluation.rule.lastCompletedDate ?? "nil"
        let dueOdom = evaluation.dueOdometer.map(String.init) ?? "nil"
        return "\(statusTag)|\(lastOdom)|\(lastDate)|\(dueOdom)"
    }

    private static func localNineAmDate(fromIsoDate raw: String, calendar: Calendar) -> Date? {
        guard let normalized = Formatting.parseIsoDate(raw) else {
            return nil
        }
        let parts = normalized.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }

        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = 9
        components.minute = 0
        components.second = 0
        return calendar.date(from: components)
    }

    private static func makeCalendarRequest(
        identifier: String,
        title: String,
        body: String,
        fireDate: Date,
        calendar: Calendar,
        userInfo: [AnyHashable: Any]
    ) -> UNNotificationRequest {
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: fireDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }
}
