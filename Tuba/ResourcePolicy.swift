import Foundation
import Network
import os

final class ResourcePolicy: Sendable {
    static let shared = ResourcePolicy()

    static let networkChanged = Notification.Name("TubaNetworkPolicyChanged")

    private struct NetworkFlags: Sendable,Equatable {
        var expensive = false
        var constrained = false
    }

    private let flags = OSAllocatedUnfairLock(initialState:NetworkFlags())
    private let monitor = NWPathMonitor()

    private init() {
        let flags = flags
        monitor.pathUpdateHandler = { path in
            let next = NetworkFlags(
                expensive:path.isExpensive,
                constrained:path.isConstrained
            )
            let changed = flags.withLock { current in
                let changed = current != next
                current = next
                return changed
            }
            if changed {
                Task { @MainActor in NotificationCenter.default.post(name:ResourcePolicy.networkChanged,object:nil) }
            }
        }
        monitor.start(queue:DispatchQueue(label:"tuba.resource-policy",qos:.utility))
    }

    var isExpensiveNetwork:Bool { flags.withLock(\.expensive) }
    var isConstrainedNetwork:Bool { flags.withLock(\.constrained) }
    var isLowPower:Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    var thermalState:ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }
    var isThermallyConstrained:Bool {
        let state = thermalState
        return state == .serious || state == .critical
    }

    var progressInterval:TimeInterval? {
        isThermallyConstrained ? 1.0/10 : (isLowPower ? 1.0/30 : nil)
    }

    var allowSpeculativeMedia:Bool {
        !isLowPower && !isThermallyConstrained && !isConstrainedNetwork
    }

    var shortsPrefetchCount:Int {
        guard allowSpeculativeMedia else { return 0 }
        if isExpensiveNetwork || thermalState == .fair { return 1 }
        return 2
    }
}
