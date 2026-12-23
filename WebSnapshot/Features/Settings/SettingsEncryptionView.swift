import SwiftUI
import SwiftData

struct SettingsEncryptionView: View {
    @EnvironmentObject private var librarySyncService: LibrarySyncService

    @ObservedObject var crypto: LibraryCryptoService

    @State private var fileState: CryptoConfigurationFileState?

    @State private var action: LibraryCryptoService.Action?
    
    @State private var failure: String?

    let settings: StorageSettings?
    
    private var folder: String? {
        guard let settings, !settings.syncEnabled, settings.storage == .fixed else {
            return nil
        }

        return settings.fixedStoragePath
    }

    private var enabled: Bool {
        settings?.encryptionEnabled == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("PDF Encryption")
                .font(.headline)

            Text("Encrypt new captures and imported copies in your local Fixed folder. Existing files stay unchanged.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }

        Picker("PDF Encryption", selection: Binding {
            enabled
        } set: {
            value in

            guard value != enabled, let fileState else {
                return
            }

            action = value ? (fileState == .absent ? .create : .enable) : .disable
        }) {
            Text("Off").tag(false)
            Text("On").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(maxWidth: 360)
        .disabled(folder == nil || fileState == nil || crypto.isBusy || librarySyncService.isImportingPDFs)
        .task(id: folder) {
            action = nil
            await refresh()
        }
        .sheet(item: $action, onDismiss: {
            Task {
                await refresh()
            }
        }) {
            operation in

            if let fileState {
                SettingsEncryptionPasswordView(crypto: crypto, action: operation, fileState: fileState)
            }
        }

        if folder == nil {
            Text("Turn off Sync and choose a local Fixed folder to use encryption.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if let failure {
            Text(failure)
                .font(.callout)
                .foregroundStyle(.red)

            Button("Retry") {
                Task {
                    await refresh()
                }
            }
            
        } else if let fileState {
            
            if case .available = fileState {
                HStack {
                    Label(crypto.isUnlocked ? "Unlocked" : "Locked", systemImage: crypto.isUnlocked ? "lock.open" : "lock")
                        .foregroundStyle(.secondary)

                    if crypto.isUnlocked {
                        Button("Lock") {
                            crypto.lock()
                        }
                    } else {
                        Button("Unlock…") {
                            action = .unlock
                        }
                    }

                    Button("Change Password…") {
                        action = .changePassword
                    }
                }
                .disabled(crypto.isBusy || librarySyncService.isImportingPDFs)

                Text("Keep a backup of Crypto/CryptoConfiguration.json. You need this file and your password to open encrypted PDFs.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Text("Names, URLs and tags remain visible. Content search, preview and export are unavailable for encrypted PDFs. Sync and folder changes are unavailable while encrypted PDFs remain in the library.")
                .font(.callout)
                .foregroundStyle(.secondary)
            
        } else {
            ProgressView().controlSize(.small)
        }

    }

    private func refresh() async {
        fileState = nil
        failure = nil

        guard folder != nil, let settings else {
            return
        }

        do {
            let result = try await crypto.inspect(settings, librarySyncService)

            if !Task.isCancelled {
                fileState = result
            }
        } catch {
            if !Task.isCancelled {
                failure = error.localizedDescription
            }
        }
    }
}

private struct SettingsEncryptionPasswordView: View {
    @Environment(\.dismiss) private var dismiss

    @Environment(\.modelContext) private var modelContext

    @EnvironmentObject private var librarySyncService: LibrarySyncService

    @ObservedObject var crypto: LibraryCryptoService

    @State private var failure: String?
    
    @State private var currentPassword = ""

    @State private var newPassword = ""

    @State private var confirmation = ""

    let action: LibraryCryptoService.Action

    let fileState: CryptoConfigurationFileState
    
    private var title: String {
        switch action {
        case .create: "Set Encryption Password"
        case .enable: "Turn On PDF Encryption"
        case .disable: "Turn Off PDF Encryption"
        case .unlock: "Unlock Encrypted PDFs"
        case .changePassword: "Change Password"
        }
    }

    private var requiresNewPassword: Bool {
        action == .create || action == .changePassword
    }

    private var canSubmit: Bool {
        if action != .create, currentPassword.isEmpty {
            return false
        }

        return !requiresNewPassword || (!newPassword.isEmpty && newPassword == confirmation)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.headline)

            if action == .create {
                Text("Choose a password you can remember. WebSnapshot cannot recover a forgotten password.")
            } else if action == .disable {
                Text("New PDFs will be saved without encryption. Existing encrypted PDFs will stay encrypted and the folder will lock.")
            } else if action == .changePassword {
                Text("After changing your password, update your backup of CryptoConfiguration.json.")
            }

            if action != .create {
                SecureField("Current password", text: $currentPassword)
            }

            if requiresNewPassword {
                SecureField("New password", text: $newPassword)

                SecureField("Confirm new password", text: $confirmation)

                if !confirmation.isEmpty, newPassword != confirmation {
                    Text("The passwords do not match.")
                        .foregroundStyle(.red)
                }
            }

            if let failure {
                Text(failure)
                    .foregroundStyle(.red)
            }

            HStack {
                if crypto.isBusy {
                    ProgressView().controlSize(.small)
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(title) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(24)
        .frame(width: 440)
        .disabled(crypto.isBusy)
        .interactiveDismissDisabled(crypto.isBusy)
        .onDisappear {
            clearPasswords()
        }
    }

    private func submit() {
        guard canSubmit, !crypto.isBusy else {
            return
        }

        failure = nil

        Task {
            do {
                try await crypto.apply(action, fileState, currentPassword: currentPassword, newPassword: newPassword, modelContext, librarySyncService)

                clearPasswords()
                dismiss()
            } catch {
                currentPassword = ""
                failure = error.localizedDescription
            }
        }
    }

    private func clearPasswords() {
        currentPassword = ""
        newPassword = ""
        confirmation = ""
    }
}

#Preview {
    
    let librarySyncService = LibrarySyncService()

    VStack(alignment: .leading, spacing: 14) {
        SettingsEncryptionView(crypto: librarySyncService.crypto, settings: nil)
    }
    .environmentObject(librarySyncService)
    .padding(18)
    .frame(width: 640, alignment: .leading)
    
}
