import AuthenticationServices
import SwiftUI
import UIKit

struct CloudSettingsLink: View {
    @Environment(CloudSyncCoordinator.self) private var cloud
    @Environment(YouTubeAccount.self) private var account

    private var statusText: String {
        if !account.connected { return "Sign in" }
        if !cloud.preferences.enabled { return "Off" }
        switch cloud.phase {
        case .idle: return "On"
        case .syncing: return "Syncing…"
        case .needsAuthorization: return "Authorize"
        case .needsRecoveryKeySetup: return "Set up key"
        case .needsRecoveryKeyUnlock: return "Unlock"
        case .offline: return "Offline"
        case .incompatibleSchema: return "Update app"
        case .error: return "Attention"
        case .disabled: return "Off"
        case .signedOut: return "Sign in"
        }
    }

    var body: some View {
        NavigationLink {
            CloudSettingsView()
        } label: {
            HStack {
                Label("Tuba Cloud", systemImage: "icloud")
                Spacer()
                Text(statusText)
                    .foregroundStyle(needsAttention ? .orange : .secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityIdentifier("settings-tuba-cloud")
    }

    private var needsAttention: Bool {
        switch cloud.phase {
        case .needsAuthorization, .needsRecoveryKeyUnlock, .incompatibleSchema, .error: true
        default: false
        }
    }
}

struct CloudSettingsView: View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @Environment(CloudSyncCoordinator.self) private var cloud
    @Environment(YouTubeAccount.self) private var account
    @Environment(\.webAuthenticationSession) private var browser

    @State private var showRecoverySetupSheet = false
    @State private var shownRecoveryKey: String?
    @State private var showUnlockSheet = false
    @State private var unlockInput = ""
    @State private var actionError: String?
    @State private var working = false
    @State private var confirmResetVault = false
    @State private var confirmDeleteAll = false
    @State private var categoryToDelete: CloudFileGroup?

    var body: some View {
        List {
            Group {
                accountSection
                if account.connected {
                    statusSection
                    categoriesSection
                    securitySection
                    dataManagementSection
                }
                privacyFooterSection
            }
            .listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
        }
        .oledList()
        .navigationTitle("Tuba Cloud")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            cloud.refreshAccountBinding()
        }
        .sheet(isPresented: $showRecoverySetupSheet) {
            RecoveryKeyBackupSheet(
                recoveryKey: shownRecoveryKey ?? cloud.pendingRecoveryKeyDisplay ?? "",
                onDismiss: {
                    shownRecoveryKey = nil
                    cloud.dismissRecoveryKeyDisplay()
                    showRecoverySetupSheet = false
                    if cloud.preferences.enabled && account.hasDriveScope {
                        Task { await cloud.syncNow(force: true) }
                    }
                }
            )
        }
        .sheet(isPresented: $showUnlockSheet) {
            RecoveryKeyUnlockSheet(
                input: $unlockInput,
                errorMessage: actionError,
                working: working,
                onUnlock: unlockVault,
                onCancel: {
                    actionError = nil
                    unlockInput = ""
                    showUnlockSheet = false
                }
            )
        }
        .confirmationDialog(
            "Reset encrypted credential vault?",
            isPresented: $confirmResetVault,
            titleVisibility: .visible
        ) {
            Button("Reset vault & generate new key", role: .destructive) {
                resetVault()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Previously encrypted watch history, FlowNeuro profiles and credentials in Google Drive will be permanently deleted and cannot be recovered. Local data on this device stays intact and will be re-encrypted with the new key.")
        }
        .confirmationDialog(
            "Delete all Tuba Cloud data from Google Drive?",
            isPresented: $confirmDeleteAll,
            titleVisibility: .visible
        ) {
            Button("Delete all cloud data", role: .destructive) {
                deleteAllCloud()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes all Tuba files from your Google Drive appDataFolder and turns off Tuba Cloud. Your local library, preferences and YouTube account remain intact.")
        }
        .confirmationDialog(
            "Delete \(categoryToDelete?.fileName ?? "category") from Google Drive?",
            isPresented: Binding(
                get: { categoryToDelete != nil },
                set: { if !$0 { categoryToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = categoryToDelete {
                Button("Delete from cloud", role: .destructive) {
                    deleteCategory(target)
                }
            }
            Button("Cancel", role: .cancel) { categoryToDelete = nil }
        } message: {
            Text("Deletes only the remote copy in Google Drive. Your local data on this device is preserved.")
        }
    }

    // MARK: - Sections

    private var accountSection: some View {
        Section {
            if !account.connected {
                Text("Tuba Cloud uses your existing YouTube Google account and stores data privately in Google Drive’s appDataFolder. No separate account or backend server is required.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                AccountLink()
            } else {
                LabeledContent("Google account", value: account.channel?.snippet.title ?? "Connected")
                if account.channel?.id == nil {
                    Text("Refresh your YouTube account to resolve your channel identifier before enabling Tuba Cloud.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    Button("Refresh YouTube account", systemImage: "arrow.clockwise") {
                        Task {
                            await account.refresh()
                            cloud.refreshAccountBinding()
                        }
                    }
                    .disabled(account.busy)
                } else {
                    Toggle("Enable Tuba Cloud", isOn: Binding(
                        get: { cloud.preferences.enabled },
                        set: { value in
                            actionError = nil
                            cloud.setEnabled(value)
                            if value && !account.hasDriveScope {
                                authorizeDrive()
                            }
                        }
                    ))
                    .accessibilityIdentifier("tuba-cloud-toggle")

                    LabeledContent("Drive access", value: account.hasDriveScope ? "Authorized" : "Not authorized")
                    if !account.hasDriveScope {
                        Button("Authorize Google Drive", systemImage: "lock.shield") {
                            authorizeDrive()
                        }
                        .disabled(account.busy || working)
                    }
                }
            }
            if let authMessage = account.message {
                Text(authMessage).font(.footnote).foregroundStyle(.orange)
            }
            if let actionError, !showUnlockSheet {
                Text(actionError).font(.footnote).foregroundStyle(.orange)
            }
        } header: {
            Text("Account")
        } footer: {
            Text("Uses only the narrow drive.appdata OAuth scope. Tuba cannot see your regular Google Drive files. Declining Drive access leaves YouTube working normally.")
        }
    }

    private var statusSection: some View {
        Section("Status") {
            HStack {
                Label("Sync status", systemImage: statusSymbol)
                Spacer()
                if cloud.busy || working {
                    ProgressView()
                } else {
                    Text(cloud.phase.label)
                        .foregroundStyle(statusColor)
                        .font(.subheadline)
                }
            }
            if let last = cloud.lastSyncedAt {
                LabeledContent("Last synced", value: last.formatted(date: .abbreviated, time: .shortened))
            }
            if cloud.pendingChangeCount > 0 {
                LabeledContent("Pending changes", value: cloud.pendingChangeCount.formatted())
            }
            if case .incompatibleSchema(let remoteVersion) = cloud.phase {
                Text("Your cloud archive uses schema v\(remoteVersion), which is newer than this build. Update Tuba before syncing. Existing cloud data has been preserved untouched.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if let err = cloud.lastErrorMessage {
                Text(err).font(.footnote).foregroundStyle(.orange)
            }
            if cloud.phase == .needsRecoveryKeyUnlock {
                Button("Enter recovery key to unlock", systemImage: "key.fill") {
                    actionError = nil
                    unlockInput = ""
                    showUnlockSheet = true
                }
            }
            if cloud.phase == .needsRecoveryKeySetup {
                Button("Set up recovery key", systemImage: "key.fill") {
                    setupVault()
                }
                .disabled(working || !account.hasDriveScope)
            }
            Button("Sync now", systemImage: "arrow.clockwise") {
                actionError = nil
                Task { await cloud.syncNow(force: true) }
            }
            .disabled(!cloud.preferences.enabled || !account.hasDriveScope || cloud.busy || working)
            .accessibilityIdentifier("tuba-cloud-sync-now")
        }
    }

    private var categoriesSection: some View {
        Section {
            ForEach(CloudCategory.allCases) { category in
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(category.displayName, isOn: Binding(
                        get: { cloud.preferences.isEnabled(category) },
                        set: { value in
                            cloud.setCategoryEnabled(value, for: category)
                        }
                    ))
                    .accessibilityIdentifier("tuba-cloud-category-\(category.rawValue)")
                    Text(category.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Synchronization categories")
        } footer: {
            Text("Disabling a category stops syncing it without deleting existing cloud copies. Private mode always pauses history and FlowNeuro uploads. Spotify refresh tokens rotate and expire after 180 days on Personal-tier apps; concurrent refreshes across devices may require signing in again.")
        }
    }

    private var securitySection: some View {
        Section {
            LabeledContent("Encryption", value: "AES-256-GCM")
            LabeledContent("Credential vault", value: vaultStatusLabel)
            if cloud.hasRemoteEncryptedArchive && !cloud.vaultUnlocked {
                Button("Unlock encrypted cloud data", systemImage: "lock.open") {
                    actionError = nil
                    unlockInput = ""
                    showUnlockSheet = true
                }
                .disabled(working)
            } else if !cloud.vaultUnlocked {
                Button("Set up recovery key", systemImage: "key") {
                    setupVault()
                }
                .disabled(working || !account.hasDriveScope)
            } else {
                Button("Generate new recovery key", systemImage: "key.horizontal") {
                    rotateKey()
                }
                .disabled(working || !account.hasDriveScope)
            }
            if cloud.vaultUnlocked || cloud.hasRemoteEncryptedArchive {
                Button("Reset encrypted vault", systemImage: "exclamationmark.shield", role: .destructive) {
                    confirmResetVault = true
                }
                .disabled(working || !account.hasDriveScope)
            }
        } header: {
            Text("Security & recovery")
        } footer: {
            Text("API keys, eligible OAuth refresh tokens, watch history and FlowNeuro profiles are encrypted locally with a random 256-bit key before upload. Only a recovery-key-wrapped copy of that key is stored in Google Drive. If you lose your recovery key, previously encrypted cloud data cannot be recovered.")
        }
    }

    private var dataManagementSection: some View {
        Section {
            Button("Restore from Google Drive", systemImage: "icloud.and.arrow.down") {
                actionError = nil
                Task { await cloud.restoreFromCloud() }
            }
            .disabled(!account.hasDriveScope || cloud.busy || working)

            if cloud.preferences.enabled {
                Button("Disable Tuba Cloud", systemImage: "icloud.slash") {
                    cloud.setEnabled(false)
                }
            }

            Menu {
                ForEach(CloudFileGroup.allCases) { group in
                    Button("Delete \(group.fileName)", role: .destructive) {
                        categoryToDelete = group
                    }
                }
            } label: {
                Label("Delete selected cloud category", systemImage: "trash")
                    .foregroundStyle(.red)
            }
            .disabled(!account.hasDriveScope || working)

            Button("Delete all Tuba Cloud data", systemImage: "trash.fill", role: .destructive) {
                confirmDeleteAll = true
            }
            .disabled(!account.hasDriveScope || working)
        } header: {
            Text("Data management")
        } footer: {
            Text("Signing out of YouTube disconnects Tuba Cloud and isolates this account’s encryption key without deleting your cloud archive.")
        }
    }

    private var privacyFooterSection: some View {
        Section {
            Link("Manage Google permissions", destination: URL(string: "https://myaccount.google.com/connections")!)
        } footer: {
            Text("Google OAuth tokens for YouTube and Drive, downloaded media, thumbnails, caches, logs and private-mode activity are never uploaded.")
        }
    }

    // MARK: - Derived Labels

    private var vaultStatusLabel: String {
        if cloud.vaultUnlocked { return "Unlocked" }
        if cloud.hasRemoteEncryptedArchive { return "Locked (key required)" }
        return "Not set up"
    }

    private var statusSymbol: String {
        switch cloud.phase {
        case .idle: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .offline: "icloud.slash"
        case .needsAuthorization, .needsRecoveryKeyUnlock, .needsRecoveryKeySetup: "exclamationmark.icloud"
        case .incompatibleSchema: "arrow.up.circle"
        case .error: "xmark.icloud"
        case .disabled, .signedOut: "icloud"
        }
    }

    private var statusColor: Color {
        switch cloud.phase {
        case .idle: .green
        case .syncing: .secondary
        case .offline, .needsAuthorization, .needsRecoveryKeySetup, .needsRecoveryKeyUnlock, .incompatibleSchema, .error: .orange
        case .disabled, .signedOut: .secondary
        }
    }

    // MARK: - Actions

    private func authorizeDrive() {
        actionError = nil
        working = true
        Task {
            defer { working = false }
            let granted = await account.authorizeDrive { url, scheme in
                try await browser.authenticate(using: url, callback: .customScheme(scheme), additionalHeaderFields: [:])
            }
            cloud.refreshAccountBinding()
            if granted && cloud.preferences.enabled {
                await cloud.syncNow(force: true)
            }
        }
    }

    private func setupVault() {
        actionError = nil
        working = true
        Task {
            defer { working = false }
            do {
                let key = try await cloud.setupNewVault()
                shownRecoveryKey = key
                showRecoverySetupSheet = true
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func rotateKey() {
        actionError = nil
        working = true
        Task {
            defer { working = false }
            do {
                let key = try await cloud.rotateRecoveryKey()
                shownRecoveryKey = key
                showRecoverySetupSheet = true
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func unlockVault() {
        actionError = nil
        working = true
        Task {
            defer { working = false }
            do {
                try await cloud.unlockWithRecoveryKey(unlockInput)
                unlockInput = ""
                showUnlockSheet = false
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func resetVault() {
        actionError = nil
        working = true
        Task {
            defer { working = false }
            do {
                let key = try await cloud.resetEncryptedVault()
                shownRecoveryKey = key
                showRecoverySetupSheet = true
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func deleteCategory(_ group: CloudFileGroup) {
        categoryToDelete = nil
        actionError = nil
        working = true
        Task {
            defer { working = false }
            do {
                try await cloud.deleteCloudCategory(group)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func deleteAllCloud() {
        actionError = nil
        working = true
        Task {
            defer { working = false }
            do {
                try await cloud.deleteAllCloudData()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}

private struct RecoveryKeyBackupSheet: View {
    let recoveryKey: String
    let onDismiss: () -> Void
    @State private var copied = false
    @State private var acknowledged = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Save your recovery key", systemImage: "key.fill")
                        .font(.headline)
                    Text("Store this key in a password manager or another safe offline location. Tuba never uploads your plaintext recovery key to Google Drive. You will need it to unlock encrypted history, FlowNeuro profiles and API keys after reinstalling or on another device.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Section("Recovery key") {
                    Text(recoveryKey)
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                        .padding(.vertical, 4)
                    Button(copied ? "Copied" : "Copy recovery key", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = recoveryKey
                        copied = true
                    }
                }
                Section {
                    Toggle("I have saved this recovery key safely", isOn: $acknowledged)
                }
            }
            .navigationTitle("Recovery key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { onDismiss() }
                        .disabled(!acknowledged)
                }
            }
        }
        .interactiveDismissDisabled(!acknowledged)
    }
}

private struct RecoveryKeyUnlockSheet: View {
    @Binding var input: String
    let errorMessage: String?
    let working: Bool
    let onUnlock: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Enter the recovery key generated when you first enabled Tuba Cloud on this Google account.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("Recovery key", text: $input, axis: .vertical)
                        .font(.system(.callout, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .lineLimit(2...4)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Unlock vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                        .disabled(working)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Unlock") { onUnlock() }
                            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}
