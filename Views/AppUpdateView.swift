import SwiftUI

struct AppUpdateView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = 0
    @State private var state = CheckState.checking
    @State private var installationFailed = false

    private enum CheckState {
        case checking, current, failed
        case available(AppUpdate)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 4) {
                    title.font(.headline)
                    Text("Current version: \(AppInfo.version)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if case .checking = state {
                    ProgressView().controlSize(.small)
                }
            }

            if case .available(let update) = state {
                if !update.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What’s New").fontWeight(.semibold)
                        ScrollView {
                            Text(verbatim: update.notes)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 160)
                    }
                }
                if update.downloadURL == nil {
                    Text("The installer is not available yet. Check the release page or try again later.")
                } else if installationFailed {
                    Text("Couldn’t start the update. Try again or download the DMG manually.")
                } else if UpdateInstaller.canInstall(update) {
                    Text("Rabbit will quit and restart after downloading and verifying the update.")
                        .foregroundStyle(.secondary)
                }
            } else if case .failed = state {
                Text("Couldn’t retrieve the latest release from GitHub. Check your connection and try again.")
            }

            HStack {
                if case .available(let update) = state {
                    Link("View Release", destination: update.releaseURL)
                    if UpdateInstaller.canInstall(update), let url = update.downloadURL {
                        Link("Download DMG", destination: url)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if case .failed = state {
                    Button("Retry") { attempt += 1 }
                        .keyboardShortcut(.defaultAction)
                } else if case .available(let update) = state, UpdateInstaller.canInstall(update) {
                    Button("Update and Restart") {
                        do {
                            try UpdateInstaller.shared.install(update)
                            dismiss()
                        } catch {
                            installationFailed = true
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                } else if case .available(let update) = state, let url = update.downloadURL {
                    Link("Download Now", destination: url)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 490)
        .task(id: attempt) {
            installationFailed = false
            state = .checking
            do {
                let update = try await AppUpdate.check(currentVersion: AppInfo.version)
                guard !Task.isCancelled else { return }
                state = update.map(CheckState.available) ?? .current
            } catch {
                if !Task.isCancelled { state = .failed }
            }
        }
    }

    private var title: Text {
        switch state {
        case .checking: Text("Checking for updates…")
        case .current: Text("Rabbit is up to date")
        case .available(let update): Text("Rabbit \(update.version) is available")
        case .failed: Text("Unable to Check for Updates")
        }
    }
}
