#if DEBUG
import AppKit
import AppCore
import SwiftUI
import VaultCore

/// Debug-only scripted walkthrough that captures the app's own windows to PNGs, for visual
/// checks without Screen Recording permission. Uses a throwaway vault with FAKE data in the
/// sandbox temp directory; never touches the real vault.
///
///   open Hesperides.app --args -uiDemo
///   → ~/Library/Containers/<bundle id>/Data/tmp/ui-demo/*.png
enum UIDemo {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-uiDemo") || isSyncHost }
    /// `-uiDemoSyncHost`: create a fake vault and offer it for pairing, then wait for syncs.
    static var isSyncHost: Bool { ProcessInfo.processInfo.arguments.contains("-uiDemoSyncHost") }
    static var outputDirectory: URL { FileManager.default.temporaryDirectory.appending(path: "ui-demo") }

    static func makeModel() -> AppModel {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ui-demo-vault")
        try? FileManager.default.removeItem(at: dir)
        return AppModel(dependencies: .live(directory: dir))
    }

    static func run(_ model: AppModel) async {
        if isSyncHost { return await runSyncHost(model) }
        let out = outputDirectory
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        await pause(); snap("01-create")
        do { try await model.createVault(password: "demo password") } catch { print("UIDemo: create failed: \(error)"); return }
        await pause(); snap("02-empty")

        let card = Record(template: Templates.card, title: "Demo Visa", fields: [
            Templates.FieldID.number: "4111111111111111", Templates.FieldID.expiration: "12/29", Templates.FieldID.securityCode: "123", Templates.FieldID.pin: "4321",
            Templates.FieldID.cardholderName: "Jane Doe", Templates.FieldID.notes: "Fake test card",
        ], favorite: true)
        let password = Record(template: Templates.password, title: "Home Wi-Fi", fields: [Templates.FieldID.password: "fake-wifi-pass", Templates.FieldID.notes: "Router in the hallway"])
        let note = Record(template: Templates.note, title: "Recovery Codes", fields: [Templates.FieldID.notes: "1111-2222\n3333-4444\n(fake)"])
        let login = Record(template: Templates.login, title: "Example Mail", fields: [
            Templates.FieldID.username: "jane@example.com", Templates.FieldID.password: "Fake-P4ss!word", Templates.FieldID.website: "mail.example.com",
            Templates.FieldID.notes: "Two-factor enabled.",
        ], customFields: [CustomField(label: "Security question", kind: .text, value: "Fake answer")])
        for record in [card, password, note, login] { add(model, record) }
        // A password change a moment later, so the detail view shows all three dates.
        await pause(1.1)
        var changed = login
        changed.fields[Templates.FieldID.password] = "Fake-N3w!word"
        try? model.save(changed, in: .init(record: login, isNew: false))
        model.lastCreatedID = login.id
        await pause(); snap("03-login-detail")
        dumpTables("03-login-detail")

        model.lastCreatedID = card.id
        await pause(); snap("04-card-detail")

        model.edit(login)
        await pause(); snap("05-edit")
        model.presentation.editing = nil

        model.presentation.showGenerator = true
        await pause(); snap("06-generator")
        model.presentation.showGenerator = false

        model.copy("Fake-P4ss!word", label: "Password")
        await pause(0.4); snap("07-toast")

        model.lock()
        await pause(); snap("08-unlock")

        do { try await model.unlock(password: "demo password") } catch { print("UIDemo: unlock failed: \(error)") }
        await pause(); snap("09-unlocked-again")

        print("UIDemo done: \(out.path)")
    }

    /// Pairs with another device, then keeps syncing. Writes `sync-host.txt` every second
    /// (status, pairing code, record titles — all fake data) for the test driver to read.
    static func runSyncHost(_ model: AppModel) async {
        let out = outputDirectory
        try? FileManager.default.removeItem(at: out)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        do { try await model.createVault(password: "demo password") } catch { print("UIDemo: create failed: \(error)"); return }
        for title in ["Demo Bank", "Demo Email", "Demo Wi-Fi"] {
            add(model, Record(template: Templates.login, title: title, fields: [Templates.FieldID.username: "jane@example.com", Templates.FieldID.password: "fake-\(title.count)"]))
        }
        model.presentation.syncSheet = .addDevice
        var paired = false
        var addedAfterPairing = false
        while true {
            await pause(1)
            model.noteActivity()  // keep the demo vault unlocked
            // Offer a fresh code whenever the last one expired, so a person has time to type it.
            if !paired, model.sync.pairingCode == nil, !model.sync.status.isWorking {
                if case .succeeded = model.sync.status {} else { model.sync.startPairingOffer() }
            }
            let status = "\(model.sync.status)"
            if !paired, case .succeeded = model.sync.status {
                paired = true
                snap("sync-paired")
                model.presentation.syncSheet = nil
                await pause(1)
                add(model, Record(template: Templates.note, title: "Added on Mac after pairing", fields: [Templates.FieldID.notes: "fake"]))
                addedAfterPairing = true
                model.presentation.syncSheet = .sync
            }
            let titles = model.payload?.activeRecords.map(\.title).sorted().joined(separator: "|") ?? "-"
            let report = """
            phase=\(model.phase)
            status=\(status)
            code=\(model.sync.pairingCode ?? "-")
            paired=\(paired) addedAfterPairing=\(addedAfterPairing)
            peers=\(model.sync.peers.map(\.displayName).joined(separator: ","))
            me=\(model.sync.ownDisplayName)
            titles=\(titles)
            """
            try? report.write(to: out.appending(path: "sync-host.txt"), atomically: true, encoding: .utf8)
        }
    }

    /// Lists table views in the main window with their row counts (sanity check for lists
    /// that window capture may not render, e.g. inside glass containers).
    private static func dumpTables(_ name: String) {
        guard let root = NSApp.windows.first(where: { $0.isVisible })?.contentView else { return }
        var lines: [String] = []
        func walk(_ view: NSView) {
            if let table = view as? NSTableView {
                lines.append("\(type(of: table)) rows=\(table.numberOfRows) frame=\(table.convert(table.bounds, to: nil))")
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        try? lines.joined(separator: "\n").write(to: outputDirectory.appending(path: "\(name)-tables.txt"), atomically: true, encoding: .utf8)
    }

    private static func add(_ model: AppModel, _ record: Record) {
        try? model.save(record, in: AppModel.EditSession(record: record, isNew: true))
    }

    private static func pause(_ seconds: Double = 1.0) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// Renders every visible window of this app (including sheets) into PNGs.
    private static func snap(_ name: String) {
        for (index, window) in NSApp.windows.enumerated() where window.isVisible && window.frame.width > 50 {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let suffix = index == 0 ? "" : "-w\(index)"
            let url = outputDirectory.appending(path: "\(name)\(suffix).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
#endif
