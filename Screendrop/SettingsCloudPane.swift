//
//  SettingsCloudPane.swift
//  Screendrop
//
//  Cloud settings: Worker URL + upload token configuration.
//  Screendrop runs no servers. Each user deploys the share worker to their own
//  Cloudflare account by pasting a setup prompt into their coding agent, then
//  pastes the worker's URL and token here. The token goes in the Keychain.
//

import AppKit
import SwiftUI

struct CloudSettingsPane: View {
    @State private var store = CloudCredentialStore.shared

    // Local form state (committed on save)
    @State private var workerURL = ""
    @State private var uploadToken = ""

    @State private var workerStatus: ConnectionStatus = .unchecked
    @State private var isLoading = true
    @State private var tokenRevealed = false
    @State private var promptCopied = false
    @State private var showsPrompt = false

    // Worker version signalling (non-blocking "update available" notice).
    @State private var deployedWorkerVersion: String?
    @State private var latestWorkerVersion: String?

    private static let versionManifestURL = "https://raw.githubusercontent.com/fayazara/screendrop-worker/main/version.json"

    private var isWorkerOutdated: Bool {
        guard let deployed = deployedWorkerVersion, let latest = latestWorkerVersion else {
            return false
        }
        return Self.isVersion(deployed, olderThan: latest)
    }

    private var isWorkerConfigured: Bool {
        !workerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && !uploadToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        SettingsPage {
            // MARK: - Connection

            Section {
                HStack(spacing: 12) {
                    Text("Worker URL")
                        .frame(width: 100, alignment: .leading)
                    TextField("Worker URL", text: $workerURL, prompt: Text("https://…workers.dev"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1)
                        .onChange(of: workerURL) { _, newValue in
                            let cleaned = newValue.components(separatedBy: .whitespacesAndNewlines).joined()
                            if cleaned != newValue {
                                workerURL = cleaned
                            }
                            fieldDidChange()
                        }
                }

                HStack(spacing: 12) {
                    Text("Upload Token")
                        .frame(width: 100, alignment: .leading)
                    Group {
                        if tokenRevealed {
                            TextField("Upload Token", text: $uploadToken, prompt: Text("Paste your token"))
                        } else {
                            SecureField("Upload Token", text: $uploadToken, prompt: Text("Paste your token"))
                        }
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1)
                    .onChange(of: uploadToken) { fieldDidChange() }

                    Button {
                        tokenRevealed.toggle()
                    } label: {
                        Image(systemName: tokenRevealed ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .disabled(uploadToken.isEmpty)
                    .help(tokenRevealed ? "Hide token" : "Reveal token")
                }

                HStack(spacing: 8) {
                    Spacer(minLength: 0)

                    // Progress and the result show in the toolbar status badge,
                    // so this row never changes width while a check runs.
                    SettingsButton(String(localized: "Verify Connection")) {
                        Task { await testWorkerConnection() }
                    }
                    .disabled(!isWorkerConfigured || workerStatus == .checking)
                }
            } header: {
                Text("Connection")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if case .failed(let message) = workerStatus {
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(Palette.record)
                            .font(.callout)
                    }
                    Text("Paste the URL and token your coding agent gives you. The token is kept in your Keychain.")
                }
            }

            // MARK: - Update notice

            if isWorkerOutdated {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.circle.fill")
                            .foregroundStyle(Palette.warning)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Worker update available")
                                .font(.callout.weight(.medium))
                            if let deployed = deployedWorkerVersion, let latest = latestWorkerVersion {
                                Text("v\(deployed) → v\(latest)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        SettingsButton(
                            promptCopied ? "Copied" : "Copy Update Prompt",
                            systemImage: promptCopied ? "checkmark" : "doc.on.doc"
                        ) {
                            copySetupPrompt()
                        }
                        .motion(.morphQuick, value: promptCopied)
                    }
                } footer: {
                    Text("Paste the prompt into your coding agent. It updates the worker and keeps your token, so there's nothing to paste back.")
                }
            }

            // MARK: - Set Up or Update

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sharing runs on your own Cloudflare account, on the free plan. Screendrop doesn't run a server, so your captures stay yours.")
                    Text("Paste this prompt into a coding agent, like Claude Code, Codex or OpenCode. It forks or clones the share worker, deploys it with R2 and D1, and gives you the URL and token to paste above. Run it again any time to update.")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    SettingsButton(
                        promptCopied ? "Copied" : "Copy Setup Prompt",
                        systemImage: promptCopied ? "checkmark" : "doc.on.doc",
                        isProminent: true
                    ) {
                        copySetupPrompt()
                    }

                    Button(showsPrompt ? "Hide Prompt" : "Show Prompt") {
                        withAnimation(.morphIfAllowed) {
                            showsPrompt.toggle()
                        }
                    }
                    .buttonStyle(.link)

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)

                if showsPrompt {
                    Text(CloudWorkerSetup.prompt(existingWorkerURL: workerURL))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } header: {
                HStack {
                    Text("Set Up or Update")
                    Spacer()
                    SettingsButton(String(localized: "View on GitHub")) {
                        NSWorkspace.shared.open(CloudWorkerSetup.repository)
                    }
                }
            } footer: {
                if !workerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Made your worker with the old Deploy to Cloudflare button? The prompt includes your worker URL, so the agent takes that worker over and keeps your links and token.")
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 6) {
                    if workerStatus == .checking {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 7, height: 7)
                    } else {
                        Circle()
                            .fill(overallStatusColor)
                            .frame(width: 7, height: 7)
                    }

                    Text(overallStatusText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
        }
        .onAppear {
            loadFromStore()
        }
        .task {
            if isWorkerConfigured {
                await testWorkerConnection()
            }
        }
    }

    // MARK: - Helpers

    private func loadFromStore() {
        isLoading = true
        workerURL = store.workerURL
        uploadToken = store.uploadToken

        DispatchQueue.main.async {
            isLoading = false
        }
    }

    // MARK: - Setup Prompt

    private func copySetupPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(CloudWorkerSetup.prompt(existingWorkerURL: workerURL), forType: .string)
        promptCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            promptCopied = false
        }
    }

    private func fieldDidChange() {
        guard !isLoading else { return }
        workerStatus = .unchecked
        deployedWorkerVersion = nil
        saveSettings()
    }

    private func saveSettings() {
        store.workerURL = workerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        store.uploadToken = uploadToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Connection Test

    private func testWorkerConnection() async {
        saveSettings()
        workerStatus = .checking

        let raw = workerURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = raw.lowercased().hasPrefix("http") ? raw : "https://\(raw)"
        let token = uploadToken.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let setupURL = URL(string: "\(base)/api/setup"),
              let pingURL = URL(string: "\(base)/api/ping") else {
            workerStatus = .failed(String(localized: "Invalid URL"))
            return
        }

        // 1. Provision the database schema (idempotent). Older worker versions
        //    without this endpoint return 404, which we tolerate.
        do {
            var request = URLRequest(url: setupURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse {
                switch http.statusCode {
                case 200, 404:
                    break
                case 401, 403:
                    workerStatus = .failed(String(localized: "Invalid token"))
                    return
                default:
                    workerStatus = .failed(String(localized: "Setup failed (HTTP \(http.statusCode))"))
                    return
                }
            }
        } catch {
            workerStatus = .failed(error.localizedDescription)
            return
        }

        // 2. Confirm connectivity + auth.
        var request = URLRequest(url: pingURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                workerStatus = .failed(String(localized: "No response"))
                return
            }

            switch http.statusCode {
            case 200:
                workerStatus = .connected
                deployedWorkerVersion = Self.decodeVersion(from: data)
                await fetchLatestWorkerInfo()
            case 401, 403:
                workerStatus = .failed(String(localized: "Invalid token"))
            default:
                workerStatus = .failed(String(localized: "HTTP \(http.statusCode)"))
            }
        } catch {
            workerStatus = .failed(error.localizedDescription)
        }
    }

    // MARK: - Worker Version

    private func fetchLatestWorkerInfo() async {
        guard let url = URL(string: Self.versionManifestURL) else { return }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            let manifest = try JSONDecoder().decode(WorkerVersionManifest.self, from: data)
            latestWorkerVersion = manifest.version
        } catch {
            // Non-blocking: if we can't reach the manifest, just skip the notice.
        }
    }

    private static func decodeVersion(from data: Data) -> String? {
        struct PingResponse: Decodable { let version: String? }
        return (try? JSONDecoder().decode(PingResponse.self, from: data))?.version
    }

    /// Numeric semantic-version comparison. Returns true if `lhs` is strictly
    /// older than `rhs` (e.g. "1.0.0" < "1.1.0").
    private static func isVersion(_ lhs: String, olderThan rhs: String) -> Bool {
        func components(_ value: String) -> [Int] {
            value
                .split(separator: ".")
                .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }

        let a = components(lhs)
        let b = components(rhs)
        let count = max(a.count, b.count)
        for index in 0..<count {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    // MARK: - Status Display

    private var overallStatusColor: Color {
        guard isWorkerConfigured else { return .gray }
        switch workerStatus {
        case .connected: return Palette.success
        case .failed: return Palette.record
        case .checking, .unchecked: return Palette.warning
        }
    }

    private var overallStatusText: String {
        if !isWorkerConfigured {
            return String(localized: "Not configured")
        }
        switch workerStatus {
        case .checking: return "Verifying…"
        case .connected: return "Connected"
        case .failed: return "Failed"
        case .unchecked: return "Not verified"
        }
    }
}

private enum ConnectionStatus: Equatable {
    case unchecked
    case checking
    case connected
    case failed(String)
}

private struct WorkerVersionManifest: Decodable {
    let version: String
}

/// The share worker's template, and the prompt that sets it up. The prompt
/// stays short and points at DEPLOY.md, so the steps can change without a new
/// Screendrop.
enum CloudWorkerSetup {
    static let repository = URL(string: "https://github.com/fayazara/screendrop-worker")!

    static func prompt(existingWorkerURL: String) -> String {
        let repo = repository.absoluteString
        let existing = existingWorkerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExisting = existing.lowercased().hasPrefix("https://")
        var text = """
        Set up the Screendrop share worker on my Cloudflare account, so the Screendrop Mac app can upload and share my screenshots and recordings. If I already have it set up, update it instead.

        """
        if hasExisting {
            text += """

            My current worker is at \(existing). Update that one rather than making a new one. If it isn't set up from a clone of \(repo) yet (for example, I made it with the old Deploy to Cloudflare button), DEPLOY.md explains how to take it over and keep my links and token.

            """
        }
        text += """

        The code is at \(repo). If you're not already in a clone of it, look on this computer for one that has DEPLOY.md and \(repo) as a remote. If there isn't one:
        - Ask me whether to fork it on my GitHub account (recommended) or just clone it.
        - Keep \(repo) as the `upstream` remote, so it can be updated later.

        Then follow DEPLOY.md in the repository, step by step. It covers installing, signing in to Cloudflare, deploying, taking over a worker I already have, and updating.

        When you're done, give me the Worker URL, and the token if there's a new one, so I can paste them into Screendrop → Settings → Cloud. Don't save the token in any file.
        """
        return text
    }
}
