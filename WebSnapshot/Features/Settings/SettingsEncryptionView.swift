import SwiftUI
import SwiftData
import WebSnapshotCrypto

struct SettingsEncryptionView: View {
    @Environment(\.modelContext) private var modelContext

    @EnvironmentObject private var librarySyncService: LibrarySyncService

    @ObservedObject var crypto: LibraryCryptoService

    @StateObject private var settingsEncryptionViewState: SettingsEncryptionViewState = SettingsEncryptionViewState()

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

    private var busy: Bool {
        crypto.isBusy || librarySyncService.isImportingPDFs || librarySyncService.convertingPDFID != nil || settingsEncryptionViewState.biometricAction != nil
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

            guard value != enabled, let fileState = settingsEncryptionViewState.fileState else {
                return
            }

            settingsEncryptionViewState.action = value ? (fileState == .absent ? .create : .enable) : .disable
        }) {
            Text("Off").tag(false)
            Text("On").tag(true)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(maxWidth: 360)
        .disabled(folder == nil || settingsEncryptionViewState.fileState == nil || busy)
        .task(id: folder) {
            settingsEncryptionViewState.action = nil
            
            settingsEncryptionViewState.biometricAction = nil
            
            settingsEncryptionViewState.confirmRemoval = false
            
            await refresh()
        }
        .task(id: settingsEncryptionViewState.biometricAction) {
            guard let biometricAction = settingsEncryptionViewState.biometricAction,
                  let fileState = settingsEncryptionViewState.fileState else {
                return
            }

            await perform(biometricAction, fileState)
        }
        .sheet(item: $settingsEncryptionViewState.action, onDismiss: {
            Task {
                await refresh()
            }
        }) {
            operation in

            if let fileState = settingsEncryptionViewState.fileState {
                SettingsEncryptionPasswordView(crypto: crypto, action: operation, fileState: fileState)
            }
        }

        if folder == nil {
            Text("Turn off Sync and choose a local Fixed folder to use encryption.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if let failure = settingsEncryptionViewState.failure {
            Text(failure)
                .font(.callout)
                .foregroundStyle(.red)

            Button("Retry") {
                Task {
                    await refresh()
                }
            }
            
        } else if let fileState = settingsEncryptionViewState.fileState {
            
            if case .available = fileState {
                HStack {
                    Label(crypto.isUnlocked ? "Unlocked" : "Locked", systemImage: crypto.isUnlocked ? "lock.open" : "lock")
                        .foregroundStyle(.secondary)

                    if crypto.isUnlocked {
                        Button("Lock") {
                            crypto.lock()
                        }
                    } else if crypto.biometricState.canUnlock {
                      
                        Button("Unlock with Touch ID") {
                            settingsEncryptionViewState.biometricAction = .unlockWithTouchID
                        }

                        Button("Use Password…") {
                            settingsEncryptionViewState.action = .unlock
                        }
                        
                    } else {
                       
                        Button("Unlock…") {
                            settingsEncryptionViewState.action = .unlock
                        }
                        
                    }

                    Button("Change Password…") {
                        settingsEncryptionViewState.action = .changePassword
                    }
                }
                .disabled(busy)

                Text("Keep a backup of Crypto/CryptoConfiguration.json and your password. To recover PDFs, choose the original Fixed folder with its configuration, then select the .wspdf files in Library → Import. Names, URLs and tags are not stored in the encrypted files.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Divider()

                touchIDSettings
                    .disabled(busy)
            }

            Text("Names, URLs and tags remain visible. Content search, preview and export are unavailable for encrypted PDFs. Sync and folder changes are unavailable while encrypted PDFs remain in the library.")
                .font(.callout)
                .foregroundStyle(.secondary)
            
        } else {
            ProgressView().controlSize(.small)
        }

    }

    private var touchIDSettings: some View {
        
        let state = crypto.biometricState

        return VStack(alignment: .leading, spacing: 8) {
            
            HStack {
                
                if state.registration == .requiresRegistration || state.registration == .invalid {
                    Label("Touch ID", systemImage: "touchid")

                    Button("Set Up Again…") {
                        settingsEncryptionViewState.action = .registerTouchID
                    }
                    .disabled(state.availability != .available)

                    Button("Remove…") {
                        settingsEncryptionViewState.confirmRemoval = true
                    }
                    
                } else {
                    
                    Toggle("Use Touch ID", isOn: Binding {
                        state.registration == .enabled
                    } set: {
                        value in
                        
                        if value {
                            settingsEncryptionViewState.action = .registerTouchID
                        } else {
                            settingsEncryptionViewState.confirmRemoval = true
                        }
                    })
                    .toggleStyle(.switch)
                    .disabled(state.registration != .enabled && state.availability != .available)
                    
                }

                if state.availability != .available {
                    
                    Button("Retry") {
                        Task {
                            await refresh()
                        }
                    }
                    
                }

                if settingsEncryptionViewState.biometricAction != nil {
                    ProgressView().controlSize(.small)
                }
            }

            Text(state.message)
                .font(.callout)
                .foregroundStyle(.secondary)

            if let biometricFailure = settingsEncryptionViewState.biometricFailure {
                Text(biometricFailure)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .alert("Turn Off Touch ID for This Folder?", isPresented: $settingsEncryptionViewState.confirmRemoval) {
            
            Button("Turn Off Touch ID", role: .destructive) {
                settingsEncryptionViewState.biometricAction = .removeTouchID
            }

            Button("Cancel", role: .cancel) {}
            
        } message: {
            Text("The folder will lock and its Touch ID registration on this Mac will move to Trash. Use your encryption password to unlock it again.")
        }
    }

    private func perform(_ operation: LibraryCryptoService.Action, _ expected: CryptoConfigurationFileState) async {
        settingsEncryptionViewState.biometricFailure = nil
        
        let requestID = crypto.accessID

        defer {
            
            if settingsEncryptionViewState.biometricAction == operation {
                settingsEncryptionViewState.biometricAction = nil
            }
            
        }

        do {
            
            try await crypto.apply(operation, expected, currentPassword: "", newPassword: "", modelContext, librarySyncService)
            
        } catch CryptoError.biometricAuthenticationCancelledByUser {
            
            // ===
            // Touch ID cancel
            //  unlockWithTouchID
            // ===
            guard operation == .unlockWithTouchID, settingsEncryptionViewState.biometricAction == operation,
                  !Task.isCancelled, crypto.accessID == requestID, settingsEncryptionViewState.fileState == expected else {
                return
            }

            settingsEncryptionViewState.action = .unlock
            
        } catch is CancellationError {
            
            return
        } catch {
            settingsEncryptionViewState.biometricFailure = error.localizedDescription
        }
    }

    private func refresh() async {
        
        settingsEncryptionViewState.fileState = nil
        
        settingsEncryptionViewState.failure = nil
        
        settingsEncryptionViewState.biometricFailure = nil

        guard folder != nil, let settings else {
            return
        }

        do {
            
            let result = try await crypto.inspect(settings, librarySyncService)

            if !Task.isCancelled {
            
                if case .available(let configuration) = result {
                    crypto.refreshBiometrics(configuration)
                }

                settingsEncryptionViewState.fileState = result
            }
        } catch {
            if !Task.isCancelled {
                settingsEncryptionViewState.failure = error.localizedDescription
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

    @State private var submitting = false

    let action: LibraryCryptoService.Action

    let fileState: CryptoConfigurationFileState
    
    private var title: String {
        switch action {
        
        case .create: "Set Encryption Password"
        
        case .enable: "Turn On PDF Encryption"
        
        case .disable: "Turn Off PDF Encryption"
        
        case .unlock: "Unlock Encrypted PDFs"
        
        case .unlockWithTouchID: "Unlock with Touch ID"
        
        case .registerTouchID: "Set Up Touch ID"
        
        case .removeTouchID: "Turn Off Touch ID"
        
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

                if crypto.biometricState.registration == .enabled {
                    Text("Set up Touch ID again after changing your password.")
                }
            } else if action == .registerTouchID {
                Text("Enter the encryption password for this folder, then verify your fingerprint. Touch ID will unlock encrypted PDFs on this Mac.")

                if crypto.biometricState.registration != .disabled {
                    Text("The previous Touch ID registration for this folder will move to Trash.")
                }
                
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
                    submitting = true
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(24)
        .frame(width: 440)
        .disabled(crypto.isBusy || submitting)
        .interactiveDismissDisabled(crypto.isBusy || submitting)
        .task(id: submitting) {
            
            if submitting {
                await submit()
            }
            
        }
        .onDisappear {
            clearPasswords()
        }
    }

    private func submit() async {
        
        defer {
            submitting = false
        }

        guard canSubmit, !crypto.isBusy else {
            return
        }

        failure = nil

        do {
            try await crypto.apply(action, fileState, currentPassword: currentPassword, newPassword: newPassword, modelContext, librarySyncService)

            clearPasswords()
            
            dismiss()
        } catch is CancellationError {
            clearPasswords()
            
            dismiss()
        } catch {
            currentPassword = ""
            failure = error.localizedDescription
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
