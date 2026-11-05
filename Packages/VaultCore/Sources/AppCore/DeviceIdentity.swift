import Foundation
#if canImport(AppKit)
import SystemConfiguration
#elseif canImport(UIKit)
import UIKit
#endif

/// How this device presents itself to other devices.
public struct DeviceIdentity: Equatable, Sendable {
    /// Generic kind shown to everyone on the network before connecting ("Mac", "iPhone", "iPad").
    public var kind: String
    /// The user-facing device name; only sent inside an encrypted sync connection.
    public var name: String

    public init(kind: String, name: String) {
        self.kind = kind
        self.name = name
    }

    public static var current: DeviceIdentity {
        #if canImport(AppKit)
        // The computer name from System Settings. (Host.current().localizedName can block
        // for seconds on network lookups.)
        DeviceIdentity(kind: "Mac", name: (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac")
        #else
        DeviceIdentity(kind: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone", name: UIDevice.current.name)
        #endif
    }
}
