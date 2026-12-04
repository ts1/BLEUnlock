import Foundation

enum PresenceWakePolicy {
    static func shouldWakeDisplay(wakeOnProximity: Bool,
                                  displaySleep: Bool,
                                  systemSleep: Bool) -> Bool {
        wakeOnProximity && displaySleep && !systemSleep
    }
}
