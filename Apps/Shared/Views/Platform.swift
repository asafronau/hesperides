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

    /// Fixed sheet width on macOS; full width on iOS.
    @ViewBuilder
    func macSheetWidth(_ width: CGFloat) -> some View {
        #if os(macOS)
        frame(width: width)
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

enum DeviceInfo {
    static var name: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }
}
