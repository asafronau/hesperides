import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Small cross-platform helpers so shared views read the same on macOS and iOS.
extension View {
    /// A text-like button: a link on macOS, borderless on iOS.
    @ViewBuilder
    func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }

    /// Sheet size on macOS (fixed width, optional minimum height); iOS sheets fill the screen.
    @ViewBuilder
    func macSheetSize(width: CGFloat? = nil, minWidth: CGFloat? = nil, minHeight: CGFloat? = nil, idealHeight: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(minWidth: width ?? minWidth, idealWidth: width, maxWidth: width, minHeight: minHeight, idealHeight: idealHeight)
        #else
        self
        #endif
    }

    /// Entry for pairing codes: uppercase letters, no autocorrection.
    @ViewBuilder
    func codeEntry() -> some View {
        #if os(iOS)
        autocorrectionDisabled().textInputAutocapitalization(.characters)
        #else
        autocorrectionDisabled()
        #endif
    }

    /// Software keyboard on iOS; no effect on macOS.
    @ViewBuilder
    func keyboard(_ type: EntryKeyboard) -> some View {
        #if os(iOS)
        keyboardType(type.uiKeyboardType)
        #else
        self
        #endif
    }

    /// Plain-text entry for secrets and identifiers: no autocorrection or capitalization.
    @ViewBuilder
    func plainEntry() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        autocorrectionDisabled()
        #endif
    }

    /// A text entry in a form. On macOS the label is drawn separately, so a font set on the
    /// field (e.g. monospaced) does not leak into the label; on iOS the label stays the
    /// field's placeholder.
    func formEntry(_ label: String) -> some View {
        #if os(macOS)
        LabeledContent(label) { labelsHidden() }
        #else
        self
        #endif
    }

    /// Title plus Cancel/Confirm actions for a sheet. macOS: title on top, buttons at the bottom.
    /// iOS: a navigation bar with the buttons in it.
    func sheetChrome(
        _ title: String,
        cancelTitle: String = "Cancel",
        onCancel: @escaping () -> Void,
        confirmTitle: String? = nil,
        canConfirm: Bool = true,
        working: Bool = false,
        onConfirm: (() -> Void)? = nil
    ) -> some View {
        SheetChrome(title: title, cancelTitle: cancelTitle, onCancel: onCancel, confirmTitle: confirmTitle,
                    canConfirm: canConfirm, working: working, onConfirm: onConfirm, content: self)
    }
}

private struct SheetChrome<Content: View>: View {
    let title: String
    let cancelTitle: String
    let onCancel: () -> Void
    let confirmTitle: String?
    let canConfirm: Bool
    let working: Bool
    let onConfirm: (() -> Void)?
    let content: Content

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.title2.weight(.semibold))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 8)
            content
            HStack {
                Spacer()
                Button(cancelTitle, role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                if let confirmTitle, let onConfirm {
                    Button(action: onConfirm) {
                        if working { ProgressView().controlSize(.small) } else { Text(confirmTitle) }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canConfirm || working)
                }
            }
            .padding(16)
        }
        #else
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(cancelTitle, role: .cancel, action: onCancel)
                    }
                    if let confirmTitle, let onConfirm {
                        ToolbarItem(placement: .confirmationAction) {
                            if working {
                                ProgressView()
                            } else {
                                Button(confirmTitle, action: onConfirm)
                                    .disabled(!canConfirm)
                            }
                        }
                    }
                }
        }
        #endif
    }
}

enum EntryKeyboard {
    case ascii, numbers, numbersAndPunctuation, url, email

    #if os(iOS)
    var uiKeyboardType: UIKeyboardType {
        switch self {
        case .ascii: .asciiCapable
        case .numbers: .numberPad
        case .numbersAndPunctuation: .numbersAndPunctuation
        case .url: .URL
        case .email: .emailAddress
        }
    }
    #endif
}

enum DeviceInfo {
    /// Generic kind shown to other devices before connecting ("Mac", "iPhone", "iPad").
    static var kind: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    /// The user-facing device name; only sent inside an encrypted sync connection.
    static var name: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }
}
