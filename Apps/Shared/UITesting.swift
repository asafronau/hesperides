#if DEBUG
import AppCore
import Foundation
import VaultCore

/// Debug builds only. With the `-uiTesting` launch argument the app runs on a throwaway vault
/// in its own temporary directory, with the fastest Argon2 settings the format allows, so UI
/// tests are quick and never touch the real vault. `-uiTestingReset` starts from no vault;
/// the `HESPERIDES_UITEST_VAULT` environment variable names the vault (default "default").
enum UITesting {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-uiTesting") }

    static func makeModel() -> AppModel {
        let info = ProcessInfo.processInfo
        let name = info.environment["HESPERIDES_UITEST_VAULT"] ?? "default"
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ui-testing", directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
        if info.arguments.contains("-uiTestingReset") { try? FileManager.default.removeItem(at: directory) }
        var dependencies = AppDependencies.live(directory: directory)
        dependencies.makeKDF = {
            KDFParameters(memoryKiB: KDFParameters.minimumMemoryKiB, iterations: KDFParameters.minimumIterations,
                          parallelism: 1, salt: Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }))
        }
        return AppModel(dependencies: dependencies)
    }
}
#endif
