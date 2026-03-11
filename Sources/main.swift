import SwiftUI
import AppKit
import Carbon
import CoreText

// MARK: - Theme Manager
class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    @Published var isDarkMode: Bool = false
    @Published var useVibrancy: Bool = true  // false = solid smooth background
    @Published var selectedProvider: String = "openai-codex"
    @Published var selectedModel: String = "gpt-5.3-codex-spark"
    @Published var useSessionMemory: Bool = false
    @Published var thinkingLevel: String = "off"
    @Published var visionModeEnabled: Bool = false
    @Published var pluginsEnabled: Bool = true

    private var systemThemeObserver: NSObjectProtocol?

    private init() {
        let defaults = UserDefaults.standard
        if let provider = defaults.string(forKey: "floatingchat.provider") {
            selectedProvider = provider
        }
        if let model = defaults.string(forKey: "floatingchat.model") {
            selectedModel = model
        }
        useSessionMemory = defaults.bool(forKey: "floatingchat.useSessionMemory")
        if let thinking = defaults.string(forKey: "floatingchat.thinkingLevel") {
            thinkingLevel = thinking
        }
        visionModeEnabled = defaults.bool(forKey: "floatingchat.visionModeEnabled")
        if defaults.object(forKey: "floatingchat.pluginsEnabled") != nil {
            pluginsEnabled = defaults.bool(forKey: "floatingchat.pluginsEnabled")
        }

        syncWithSystemAppearance()

        systemThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncWithSystemAppearance()
        }
    }

    deinit {
        if let observer = systemThemeObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    func setModel(provider: String, model: String) {
        selectedProvider = provider
        selectedModel = model
        UserDefaults.standard.set(provider, forKey: "floatingchat.provider")
        UserDefaults.standard.set(model, forKey: "floatingchat.model")
    }

    func setSessionMemory(_ enabled: Bool) {
        useSessionMemory = enabled
        UserDefaults.standard.set(enabled, forKey: "floatingchat.useSessionMemory")
    }

    func setThinkingLevel(_ level: String) {
        thinkingLevel = level
        UserDefaults.standard.set(level, forKey: "floatingchat.thinkingLevel")
    }

    func setVisionMode(_ enabled: Bool) {
        visionModeEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "floatingchat.visionModeEnabled")
    }

    func setPluginsEnabled(_ enabled: Bool) {
        pluginsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "floatingchat.pluginsEnabled")
    }

    func syncWithSystemAppearance() {
        let systemDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isDarkMode != systemDark {
            isDarkMode = systemDark
        }
    }
}

// MARK: - Chorus Typography
enum ChorusStyle {
    private static var didRegisterFonts = false

    static func registerBundledFonts() {
        guard !didRegisterFonts else { return }
        didRegisterFonts = true

        let fileNames = [
            "Geist-VariableFont_wght.ttf",
            "GeistMono-VariableFont_wght.ttf",
        ]

        for fileName in fileNames {
            if let url = Bundle.module.url(forResource: fileName, withExtension: nil, subdirectory: "fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if NSFont(name: "GeistMono", size: size) != nil {
            return .custom("GeistMono", size: size).weight(weight)
        }
        if NSFont(name: "Geist Mono", size: size) != nil {
            return .custom("Geist Mono", size: size).weight(weight)
        }
        if NSFont(name: "JetBrains Mono", size: size) != nil {
            return .custom("JetBrains Mono", size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        if NSFont(name: "Geist", size: size) != nil {
            return .custom("Geist", size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }
}

extension Notification.Name {
    static let floatingChatClearMessages = Notification.Name("floatingChatClearMessages")
    static let floatingChatPasteFromClipboard = Notification.Name("floatingChatPasteFromClipboard")
}

// MARK: - Screen Capture
enum ScreenCaptureManager {
    static func captureScreenExcludingFloatingChat() async -> Data? {
        // No-flash path: capture everything below our window in compositing order.
        if let data = await captureBelowFloatingChatWindow() {
            return data
        }

        // Fallback path: hide, capture, restore (may briefly flash).
        return await captureWithHideRestoreFallback()
    }

    @MainActor
    private static func captureBelowFloatingChatWindow() async -> Data? {
        guard let window = appDelegateInstance?.window, window.isVisible else { return nil }
        let windowID = CGWindowID(window.windowNumber)

        guard let cgImage = CGWindowListCreateImage(
            .infinite,
            .optionOnScreenBelowWindow,
            windowID,
            [.bestResolution, .boundsIgnoreFraming]
        ) else {
            return nil
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    private static func captureWithHideRestoreFallback() async -> Data? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("floatingchat-screen-\(UUID().uuidString).png")

        let shouldRestore = await MainActor.run { () -> Bool in
            guard let window = appDelegateInstance?.window else { return false }
            let wasVisible = window.isVisible
            if wasVisible {
                window.orderOut(nil)
            }
            return wasVisible
        }

        try? await Task.sleep(nanoseconds: 90_000_000)

        let captureSucceeded = await Task.detached(priority: .userInitiated) { () -> Bool in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", tempURL.path]
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch {
                return false
            }
        }.value

        let imageData: Data? = captureSucceeded ? (try? Data(contentsOf: tempURL)) : nil
        try? FileManager.default.removeItem(at: tempURL)

        await MainActor.run {
            guard shouldRestore, let window = appDelegateInstance?.window else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeMain()
        }

        return imageData
    }
}

// MARK: - Message Model
struct ChatMessage: Identifiable, Equatable {
    let id = UUID()
    let sender: String
    let text: String
    let isUser: Bool
    let thinking: String?
    let toolCalls: [String]
    let timestamp: Date = Date()
}

// MARK: - Pi Agent Manager
final class PiAgentManager {
    static let shared = PiAgentManager()

    private let piPath: String
    private let dataDir: URL
    private let sessionDir: URL

    private let maxSessionBytesForContinue: UInt64 = 80_000
    private let perfLogPath = "/tmp/floatingchat-perf.log"

    private let rpcQueue = DispatchQueue(label: "FloatingChat.PiRPC")
    private var rpcProcess: Process?
    private var rpcInput: FileHandle?
    private var rpcOutputHandle: FileHandle?
    private var rpcOutputSource: DispatchSourceRead?
    private var rpcBuffer = Data()
    private var activePromptId: String?
    private var activePromptText: String = ""
    private var activePromptThinking: String = ""
    private var activePromptToolCalls: [String] = []

    struct PiAssistantOutput {
        let text: String
        let thinking: String?
        let toolCalls: [String]
    }

    private var pendingPromptContinuations: [String: CheckedContinuation<PiAssistantOutput, Error>] = [:]
    private var pendingPromptStartTimes: [String: Date] = [:]
    private var rpcConfigKey: String?

    var isPiAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: piPath)
    }

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.dataDir = appSupport.appendingPathComponent("FloatingChat", isDirectory: true)
        self.sessionDir = dataDir.appendingPathComponent("sessions/floatingchat", isDirectory: true)

        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        let bundlePi = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/pi").path
        let possiblePiPaths = [
            bundlePi,
            NSHomeDirectory() + "/.nvm/versions/node/v22.16.0/bin/pi",
            "/opt/homebrew/bin/pi",
            "/usr/local/bin/pi",
        ]

        self.piPath = possiblePiPaths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? bundlePi
    }

    deinit {
        rpcQueue.sync {
            shutdownRPCLocked()
        }
    }

    func invalidateRPCProcess() {
        rpcQueue.async {
            self.shutdownRPCLocked()
        }
    }

    func chat(_ message: String, screenshotData: Data? = nil) async -> PiAssistantOutput {
        guard isPiAvailable else {
            return PiAssistantOutput(
                text: "Pi is not available. Please install @mariozechner/pi-coding-agent or bundle pi with the app.",
                thinking: nil,
                toolCalls: []
            )
        }

        do {
            return try await promptViaPersistentRPC(message, screenshotData: screenshotData)
        } catch {
            return PiAssistantOutput(
                text: "Pi error: \(error.localizedDescription)",
                thinking: nil,
                toolCalls: []
            )
        }
    }

    private func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment

        if let apiKey = UserDefaults.standard.string(forKey: "anthropicAPIKey"), !apiKey.isEmpty {
            env["ANTHROPIC_API_KEY"] = apiKey
        }

        if let apiKey = UserDefaults.standard.string(forKey: "openRouterAPIKey"), !apiKey.isEmpty {
            env["OPENROUTER_API_KEY"] = apiKey
        }

        if let apiKey = UserDefaults.standard.string(forKey: "openAIAPIKey"), !apiKey.isEmpty {
            env["OPENAI_API_KEY"] = apiKey
        }

        if let apiKey = UserDefaults.standard.string(forKey: "openaiAPIKey"), !apiKey.isEmpty {
            env["OPENAI_API_KEY"] = apiKey
        }

        return env
    }

    private func modelSelection() -> (provider: String, model: String) {
        let defaults = UserDefaults.standard
        let provider = defaults.string(forKey: "floatingchat.provider") ?? "openai-codex"
        let model = defaults.string(forKey: "floatingchat.model") ?? "gpt-5.3-codex-spark"
        return (provider, model)
    }

    private func modelSupportsImages(provider: String, model: String) -> Bool {
        if provider == "openai-codex" && model == "gpt-5.3-codex-spark" {
            return false
        }
        return true
    }

    private func adjustedSelection(forScreenshot: Bool) -> (provider: String, model: String, usedFallback: Bool) {
        let selected = modelSelection()
        guard forScreenshot else {
            return (selected.provider, selected.model, false)
        }

        if modelSupportsImages(provider: selected.provider, model: selected.model) {
            return (selected.provider, selected.model, false)
        }

        if selected.provider == "openai-codex" {
            return (selected.provider, "gpt-5.3-codex", true)
        }

        if selected.provider == "openrouter" {
            return (selected.provider, "openai/gpt-5", true)
        }

        return (selected.provider, selected.model, false)
    }

    private func latestSessionSizeBytes() -> UInt64? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: sessionDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let jsonl = files.filter { $0.pathExtension == "jsonl" }
        guard let latest = jsonl.max(by: {
            let l = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let r = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return l < r
        }) else {
            return nil
        }

        let size = (try? latest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return UInt64(size)
    }

    private func shouldContinueSession() -> Bool {
        guard let sessionSize = latestSessionSizeBytes() else { return true }
        return sessionSize <= maxSessionBytesForContinue
    }

    private func appendPerfLog(_ line: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let fullLine = "[\(timestamp)] \(line)\n"
        guard let data = fullLine.data(using: .utf8) else { return }

        let url = URL(fileURLWithPath: perfLogPath)
        if FileManager.default.fileExists(atPath: perfLogPath),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(data)
        } else {
            try? data.write(to: url)
        }
    }

    private func rpcArgs(continueSession: Bool, provider: String, model: String, thinking: String, pluginsEnabled: Bool) -> [String] {
        var args: [String] = [
            "--mode", "rpc",
            "--session-dir", sessionDir.path,
            "--no-tools",
            "--provider", provider,
            "--model", model,
            "--thinking", thinking,
            "--system", "You are π, a concise and helpful assistant in FloatingChat. Keep answers short and useful.",
        ]

        if !pluginsEnabled {
            args += ["--no-extensions", "--no-skills", "--no-themes", "--no-prompt-templates"]
        }

        if continueSession {
            args.append("--continue")
        }

        return args
    }

    private func promptViaPersistentRPC(_ message: String, screenshotData: Data? = nil) async throws -> PiAssistantOutput {
        let includesScreenshot = screenshotData != nil
        let selection = adjustedSelection(forScreenshot: includesScreenshot)
        let thinking = ThemeManager.shared.thinkingLevel
        let pluginsEnabled = ThemeManager.shared.pluginsEnabled
        let continueSession = ThemeManager.shared.useSessionMemory && shouldContinueSession()
        let sessionSize = latestSessionSizeBytes() ?? 0
        let configKey = "\(selection.provider)|\(selection.model)|\(thinking)|\(continueSession)|plugins=\(pluginsEnabled)"

        return try await withCheckedThrowingContinuation { continuation in
            rpcQueue.async {
                do {
                    try self.ensureRPCProcessLocked(configKey: configKey, continueSession: continueSession, provider: selection.provider, model: selection.model, thinking: thinking, pluginsEnabled: pluginsEnabled)

                    let requestId = UUID().uuidString
                    self.activePromptId = requestId
                    self.activePromptText = ""
                    self.activePromptThinking = ""
                    self.activePromptToolCalls = []
                    self.pendingPromptContinuations[requestId] = continuation
                    self.pendingPromptStartTimes[requestId] = Date()

                    let pid = self.rpcProcess?.processIdentifier ?? 0
                    self.appendPerfLog("START provider=\(selection.provider) model=\(selection.model) thinking=\(thinking) continue=\(continueSession) plugins=\(pluginsEnabled) screenshot=\(includesScreenshot) fallbackModel=\(selection.usedFallback) rpcPid=\(pid) sessionBytes=\(sessionSize)")

                    var payload: [String: Any] = [
                        "id": requestId,
                        "type": "prompt",
                        "message": message,
                    ]

                    if let screenshotData {
                        payload["images"] = [[
                            "type": "image",
                            "data": screenshotData.base64EncodedString(),
                            "mimeType": "image/png",
                        ]]
                    }

                    try self.sendJSONLineLocked(payload)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func ensureRPCProcessLocked(configKey: String, continueSession: Bool, provider: String, model: String, thinking: String, pluginsEnabled: Bool) throws {
        if let process = rpcProcess, process.isRunning, rpcConfigKey == configKey {
            return
        }

        shutdownRPCLocked()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: piPath)
        process.arguments = rpcArgs(continueSession: continueSession, provider: provider, model: model, thinking: thinking, pluginsEnabled: pluginsEnabled)

        var processEnv = environment()
        let existingPath = processEnv["PATH"] ?? ""
        processEnv["PATH"] = NSHomeDirectory() + "/.nvm/versions/node/v22.16.0/bin:/opt/homebrew/bin:/usr/local/bin:" + existingPath
        process.environment = processEnv
        process.currentDirectoryURL = dataDir

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        process.terminationHandler = { [weak self] _ in
            self?.rpcQueue.async {
                guard let self else { return }
                self.failAllPendingLocked(error: NSError(domain: "FloatingChatPi", code: -2, userInfo: [NSLocalizedDescriptionKey: "Pi RPC process terminated"]))
                self.shutdownRPCLocked()
            }
        }

        try process.run()

        rpcProcess = process
        rpcInput = stdinPipe.fileHandleForWriting
        rpcOutputHandle = stdoutPipe.fileHandleForReading
        rpcConfigKey = configKey

        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: rpcQueue)
        source.setEventHandler { [weak self] in
            self?.readRPCOutputLocked()
        }
        source.setCancelHandler { [weak self] in
            self?.rpcOutputHandle = nil
        }
        rpcOutputSource = source
        source.resume()

        stderrPipe.fileHandleForReading.readabilityHandler = { _ in }
    }

    private func shutdownRPCLocked() {
        rpcOutputSource?.cancel()
        rpcOutputSource = nil

        rpcOutputHandle?.readabilityHandler = nil
        rpcOutputHandle = nil

        if let process = rpcProcess, process.isRunning {
            process.terminate()
        }

        rpcProcess = nil
        rpcInput = nil
        rpcBuffer.removeAll(keepingCapacity: false)
        activePromptId = nil
        activePromptText = ""
        activePromptThinking = ""
        activePromptToolCalls = []
        rpcConfigKey = nil
    }

    private func sendJSONLineLocked(_ object: [String: Any]) throws {
        guard let input = rpcInput else {
            throw NSError(domain: "FloatingChatPi", code: -3, userInfo: [NSLocalizedDescriptionKey: "Pi RPC input unavailable"])
        }

        let data = try JSONSerialization.data(withJSONObject: object)
        var line = data
        line.append(0x0A)
        input.write(line)
    }

    private func readRPCOutputLocked() {
        guard let handle = rpcOutputHandle else { return }
        let chunk = handle.availableData
        guard !chunk.isEmpty else { return }

        rpcBuffer.append(chunk)
        while let newlineIndex = rpcBuffer.firstIndex(of: 0x0A) {
            let lineData = rpcBuffer.subdata(in: 0..<newlineIndex)
            rpcBuffer.removeSubrange(0...newlineIndex)
            guard !lineData.isEmpty else { continue }
            guard let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { continue }
            handleRPCMessageLocked(json)
        }
    }

    private func handleRPCMessageLocked(_ json: [String: Any]) {
        guard let type = json["type"] as? String else { return }

        if type == "extension_ui_request" {
            autoRespondToExtensionUIIfNeededLocked(json)
            return
        }

        if type == "response" {
            guard let id = json["id"] as? String,
                  let command = json["command"] as? String,
                  command == "prompt" else {
                return
            }

            let success = (json["success"] as? Bool) ?? false
            if !success {
                let errorText = (json["error"] as? String) ?? "Pi prompt failed"
                finishPromptLocked(id: id, result: .failure(NSError(domain: "FloatingChatPi", code: -4, userInfo: [NSLocalizedDescriptionKey: errorText])))
            }
            return
        }

        if type == "message_update",
           let event = json["assistantMessageEvent"] as? [String: Any],
           activePromptId != nil,
           let eventType = event["type"] as? String {
            switch eventType {
            case "text_delta":
                if let delta = event["delta"] as? String {
                    activePromptText += delta
                }
            case "thinking_delta":
                if let delta = event["delta"] as? String {
                    activePromptThinking += delta
                }
            case "toolcall_end":
                if let label = formatToolCallLabel(from: event), !label.isEmpty {
                    activePromptToolCalls.append(label)
                }
            default:
                break
            }
            return
        }

        if type == "turn_end",
           let promptId = activePromptId {
            if let assistantError = extractAssistantError(from: json["message"]) {
                finishPromptLocked(id: promptId, result: .failure(NSError(domain: "FloatingChatPi", code: -6, userInfo: [NSLocalizedDescriptionKey: assistantError])))
            } else {
                var output = extractAssistantOutput(from: json["message"]) ?? PiAssistantOutput(
                    text: activePromptText,
                    thinking: activePromptThinking.isEmpty ? nil : activePromptThinking,
                    toolCalls: activePromptToolCalls
                )

                if output.text.isEmpty {
                    output = PiAssistantOutput(text: activePromptText, thinking: output.thinking, toolCalls: output.toolCalls)
                }
                if (output.thinking ?? "").isEmpty, !activePromptThinking.isEmpty {
                    output = PiAssistantOutput(text: output.text, thinking: activePromptThinking, toolCalls: output.toolCalls)
                }
                if output.toolCalls.isEmpty, !activePromptToolCalls.isEmpty {
                    output = PiAssistantOutput(text: output.text, thinking: output.thinking, toolCalls: activePromptToolCalls)
                }

                let trimmed = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                output = PiAssistantOutput(text: trimmed.isEmpty ? "(no response)" : trimmed, thinking: output.thinking, toolCalls: output.toolCalls)
                finishPromptLocked(id: promptId, result: .success(output))
            }
            activePromptId = nil
            activePromptText = ""
            activePromptThinking = ""
            activePromptToolCalls = []
        }
    }

    private func autoRespondToExtensionUIIfNeededLocked(_ json: [String: Any]) {
        guard let method = json["method"] as? String,
              let id = json["id"] as? String else { return }

        let needsResponse = ["select", "confirm", "input", "editor"].contains(method)
        guard needsResponse else { return }

        try? sendJSONLineLocked([
            "type": "extension_ui_response",
            "id": id,
            "cancelled": true,
        ])
    }

    private func extractAssistantText(from messageAny: Any?) -> String? {
        guard let message = messageAny as? [String: Any],
              let role = message["role"] as? String,
              role == "assistant" else {
            return nil
        }

        if let content = message["content"] as? String {
            return content
        }

        guard let blocks = message["content"] as? [[String: Any]] else {
            return nil
        }

        let texts = blocks.compactMap { block -> String? in
            guard let type = block["type"] as? String, type == "text" else { return nil }
            return block["text"] as? String
        }

        return texts.joined()
    }

    private func extractAssistantOutput(from messageAny: Any?) -> PiAssistantOutput? {
        guard let message = messageAny as? [String: Any],
              let role = message["role"] as? String,
              role == "assistant" else {
            return nil
        }

        if let content = message["content"] as? String {
            return PiAssistantOutput(text: content, thinking: nil, toolCalls: [])
        }

        guard let blocks = message["content"] as? [[String: Any]] else {
            return nil
        }

        var textParts: [String] = []
        var thinkingParts: [String] = []
        var toolCalls: [String] = []

        for block in blocks {
            guard let type = block["type"] as? String else { continue }

            switch type {
            case "text":
                if let text = block["text"] as? String {
                    textParts.append(text)
                }
            case "thinking":
                if let thinking = block["thinking"] as? String {
                    thinkingParts.append(thinking)
                }
            case "toolCall":
                let name = (block["name"] as? String) ?? "tool"
                if let args = block["arguments"],
                   JSONSerialization.isValidJSONObject(args),
                   let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
                   let argsText = String(data: data, encoding: .utf8) {
                    toolCalls.append("\(name)(\(argsText))")
                } else {
                    toolCalls.append(name)
                }
            default:
                continue
            }
        }

        let text = textParts.joined()
        let thinking = thinkingParts.joined(separator: "\n\n")

        return PiAssistantOutput(
            text: text,
            thinking: thinking.isEmpty ? nil : thinking,
            toolCalls: toolCalls
        )
    }

    private func formatToolCallLabel(from event: [String: Any]) -> String? {
        let toolCall = event["toolCall"] as? [String: Any]
        let name = (toolCall?["name"] as? String) ?? (event["name"] as? String) ?? (event["toolName"] as? String) ?? "tool"

        if let args = toolCall?["arguments"],
           JSONSerialization.isValidJSONObject(args),
           let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
           let argsText = String(data: data, encoding: .utf8) {
            return "\(name)(\(argsText))"
        }

        if let args = event["arguments"],
           JSONSerialization.isValidJSONObject(args),
           let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
           let argsText = String(data: data, encoding: .utf8) {
            return "\(name)(\(argsText))"
        }

        return name
    }

    private func extractAssistantError(from messageAny: Any?) -> String? {
        guard let message = messageAny as? [String: Any],
              let role = message["role"] as? String,
              role == "assistant" else {
            return nil
        }

        if let stopReason = message["stopReason"] as? String,
           stopReason == "error",
           let errorMessage = message["errorMessage"] as? String,
           !errorMessage.isEmpty {
            return errorMessage
        }

        return nil
    }

    private func finishPromptLocked(id: String, result: Result<PiAssistantOutput, Error>) {
        guard let continuation = pendingPromptContinuations.removeValue(forKey: id) else { return }

        if let startedAt = pendingPromptStartTimes.removeValue(forKey: id) {
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            let outputChars: Int
            switch result {
            case .success(let output): outputChars = output.text.count
            case .failure: outputChars = 0
            }
            appendPerfLog("END elapsedMs=\(elapsedMs) outputChars=\(outputChars)")
        }

        continuation.resume(with: result)
    }

    private func failAllPendingLocked(error: Error) {
        let all = pendingPromptContinuations
        pendingPromptContinuations.removeAll()
        pendingPromptStartTimes.removeAll()
        activePromptId = nil
        activePromptText = ""
        activePromptThinking = ""
        activePromptToolCalls = []

        for (_, continuation) in all {
            continuation.resume(throwing: error)
        }
    }
}

// MARK: - Message Row View
struct MessageBubble: View {
    let message: ChatMessage
    @ObservedObject var theme = ThemeManager.shared
    @State private var showThinking = false
    @State private var showToolCalls = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if message.isUser {
                MarkdownTextView(markdown: message.text, isDark: theme.isDarkMode)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    Text("π ")
                        .font(ChorusStyle.mono(15, .semibold))
                        .foregroundColor(.blue)
                    MarkdownTextView(markdown: message.text, isDark: theme.isDarkMode)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let thinking = message.thinking, !thinking.isEmpty {
                    DisclosureGroup(isExpanded: $showThinking) {
                        Text(thinking)
                            .font(ChorusStyle.mono(13, .regular))
                            .foregroundColor(theme.isDarkMode ? Color.white.opacity(0.78) : Color.black.opacity(0.72))
                            .textSelection(.enabled)
                            .padding(.top, 4)
                    } label: {
                        Text("Thinking")
                            .font(ChorusStyle.mono(11, .semibold))
                            .foregroundColor(theme.isDarkMode ? Color.white.opacity(0.62) : Color.black.opacity(0.55))
                    }
                }

                if !message.toolCalls.isEmpty {
                    DisclosureGroup(isExpanded: $showToolCalls) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(message.toolCalls, id: \.self) { call in
                                Text(call)
                                    .font(ChorusStyle.mono(12, .regular))
                                    .foregroundColor(theme.isDarkMode ? Color.white.opacity(0.74) : Color.black.opacity(0.68))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.top, 4)
                    } label: {
                        Text("Tool calls (\(message.toolCalls.count))")
                            .font(ChorusStyle.mono(11, .semibold))
                            .foregroundColor(theme.isDarkMode ? Color.white.opacity(0.62) : Color.black.opacity(0.55))
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private enum MarkdownBlock {
    case markdown(String)
    case code(language: String?, code: String)
}

private func parseMarkdownBlocks(_ text: String) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var current = ""
    var inCode = false
    var codeLang: String?
    var codeBuffer = ""

    for line in text.components(separatedBy: "\n") {
        if line.hasPrefix("```") {
            let fence = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if inCode {
                blocks.append(.code(language: codeLang?.isEmpty == true ? nil : codeLang, code: codeBuffer))
                inCode = false
                codeLang = nil
                codeBuffer = ""
            } else {
                if !current.isEmpty {
                    blocks.append(.markdown(current))
                    current = ""
                }
                inCode = true
                codeLang = fence.isEmpty ? nil : fence
            }
            continue
        }

        if inCode {
            codeBuffer += (codeBuffer.isEmpty ? "" : "\n") + line
        } else {
            current += (current.isEmpty ? "" : "\n") + line
        }
    }

    if inCode {
        blocks.append(.code(language: codeLang, code: codeBuffer))
    } else if !current.isEmpty {
        blocks.append(.markdown(current))
    }

    return blocks.isEmpty ? [.markdown(text)] : blocks
}

private struct MarkdownTextView: View {
    let markdown: String
    let isDark: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(parseMarkdownBlocks(markdown).enumerated()), id: \.offset) { _, block in
                switch block {
                case .markdown(let text):
                    if let attributed = try? AttributedString(markdown: text) {
                        Text(attributed)
                            .font(ChorusStyle.mono(15, .regular))
                            .foregroundColor(isDark ? .white : .black)
                            .textSelection(.enabled)
                    } else {
                        Text(text)
                            .font(ChorusStyle.mono(15, .regular))
                            .foregroundColor(isDark ? .white : .black)
                            .textSelection(.enabled)
                    }
                case .code(let language, let code):
                    VStack(alignment: .leading, spacing: 4) {
                        if let language, !language.isEmpty {
                            Text(language)
                                .font(ChorusStyle.mono(11, .semibold))
                                .foregroundColor(isDark ? Color.white.opacity(0.65) : Color.black.opacity(0.55))
                        }
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(highlightedCode(code, language: language, isDark: isDark))
                                .font(ChorusStyle.mono(13, .regular))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isDark ? Color.black.opacity(0.35) : Color(red: 0.90, green: 0.86, blue: 0.78).opacity(0.9))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
    }
}

private func highlightedCode(_ code: String, language: String?, isDark: Bool) -> AttributedString {
    var attributed = AttributedString(code)
    attributed.foregroundColor = isDark ? .white : .black

    let lang = (language ?? "").lowercased()
    let keywords: [String]
    if lang.contains("swift") {
        keywords = ["func", "let", "var", "struct", "class", "if", "else", "return", "import", "guard"]
    } else if lang.contains("js") || lang.contains("ts") || lang.contains("javascript") || lang.contains("typescript") {
        keywords = ["function", "const", "let", "var", "if", "else", "return", "import", "export", "async", "await"]
    } else if lang.contains("python") || lang == "py" {
        keywords = ["def", "class", "if", "elif", "else", "return", "import", "from", "for", "while", "async", "await"]
    } else {
        return attributed
    }

    let ns = NSString(string: code)
    for keyword in keywords {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: keyword) + "\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
        let matches = regex.matches(in: code, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            if let stringRange = Range(match.range, in: code),
               let range = Range(stringRange, in: attributed) {
                attributed[range].foregroundColor = isDark ? Color.orange.opacity(0.95) : Color(red: 0.62, green: 0.34, blue: 0.15)
            }
        }
    }

    return attributed
}

// MARK: - Visual Effect Blur (NSVisualEffectView wrapper)
struct VisualEffectBlur: NSViewRepresentable {
    var isDark: Bool = false
    
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.appearance = isDark ? NSAppearance(named: .vibrantDark) : NSAppearance(named: .vibrantLight)
        return view
    }
    
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.appearance = isDark ? NSAppearance(named: .vibrantDark) : NSAppearance(named: .vibrantLight)
    }
}

// MARK: - Background View (switches between vibrancy and solid)
struct BubbleBackground: View {
    @ObservedObject var theme = ThemeManager.shared
    
    var body: some View {
        if theme.useVibrancy {
            VisualEffectBlur(isDark: theme.isDarkMode)
        } else {
            // Solid smooth background (Ghostty light background tone)
            RoundedRectangle(cornerRadius: 0)
                .fill(theme.isDarkMode ? Color.black.opacity(0.42) : Color(red: 0.961, green: 0.945, blue: 0.922).opacity(0.72))
        }
    }
}

// MARK: - Action Button
struct ActionButton: View {
    let icon: String
    let label: String?
    let action: () -> Void
    @ObservedObject var theme = ThemeManager.shared
    
    init(icon: String, label: String? = nil, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.action = action
    }
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                if let label = label {
                    Text(label)
                        .font(.system(size: 14, weight: .medium))
                }
            }
            .foregroundColor(theme.isDarkMode ? .white : .black)
            .padding(.horizontal, label != nil ? 16 : 12)
            .padding(.vertical, 10)
            .background(BubbleBackground())
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Chat View Model
@MainActor
class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var isTyping: Bool = false

    private let pi = PiAgentManager.shared

    private let maxMessages = 120

    func addMessage(_ text: String, isUser: Bool, sender: String = "π", thinking: String? = nil, toolCalls: [String] = []) {
        let message = ChatMessage(sender: sender, text: text, isUser: isUser, thinking: thinking, toolCalls: toolCalls)
        messages.append(message)

        if messages.count > maxMessages {
            messages.removeFirst(messages.count - maxMessages)
        }
    }

    func start() {
        guard messages.isEmpty else { return }
        addMessage("Hi, I'm π. Ask me anything.", isUser: false, sender: "π")
    }

    func sendUserMessage(_ text: String, includeScreenshot: Bool) {
        addMessage(text, isUser: true)
        isTyping = true

        Task(priority: .userInitiated) { [weak self, pi] in
            let screenshotData = includeScreenshot ? await ScreenCaptureManager.captureScreenExcludingFloatingChat() : nil
            let response = await pi.chat(text, screenshotData: screenshotData)
            guard let self else { return }
            self.isTyping = false
            if includeScreenshot && screenshotData == nil {
                self.addMessage("I couldn't capture the screen, so I sent text only. Check Screen Recording permission for FloatingChat.", isUser: false, sender: "π")
            }
            self.addMessage(response.text, isUser: false, sender: "π", thinking: response.thinking, toolCalls: response.toolCalls)
        }
    }
}

// MARK: - Main Chat Overlay View
struct ChatOverlayView: View {
    @StateObject private var viewModel = ChatViewModel()
    @ObservedObject var theme = ThemeManager.shared
    @State private var inputText: String = ""
    @State private var localKeyMonitor: Any?
    @FocusState private var inputFocused: Bool

    private let messageBottomAnchor = "message-bottom-anchor"
    private let composerHeight: CGFloat = 52

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.isDarkMode ? Color(red: 0.12, green: 0.12, blue: 0.14).opacity(0.9) : Color(red: 0.961, green: 0.945, blue: 0.922).opacity(0.95))

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("π")
                        .font(ChorusStyle.mono(13, .semibold))
                        .foregroundColor(.blue)

                    Text(theme.selectedModel)
                        .font(ChorusStyle.mono(11, .regular))
                        .foregroundColor(theme.isDarkMode ? Color.white.opacity(0.72) : Color.black.opacity(0.62))
                        .lineLimit(1)

                    if theme.visionModeEnabled {
                        Text("⌃C Vision")
                            .font(ChorusStyle.mono(10, .semibold))
                            .foregroundColor(Color.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(Color.orange.opacity(theme.isDarkMode ? 0.25 : 0.18))
                            )
                    }

                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 34)

                Divider()
                    .overlay(theme.isDarkMode ? Color.white.opacity(0.14) : Color.black.opacity(0.08))

                ScrollViewReader { proxy in
                    ZStack(alignment: .bottom) {
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(viewModel.messages) { message in
                                    MessageBubble(message: message)
                                }

                                if viewModel.isTyping {
                                    HStack {
                                        TypingIndicator()
                                        Spacer(minLength: 44)
                                    }
                                }

                                Color.clear
                                    .frame(height: 1)
                                    .id(messageBottomAnchor)
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 10)
                            .padding(.bottom, composerHeight + 12)
                        }
                        .clipped()
                        .onAppear {
                            DispatchQueue.main.async {
                                scrollToBottom(proxy, animated: false)
                            }
                        }
                        .onChange(of: viewModel.messages.count) { _ in
                            DispatchQueue.main.async {
                                scrollToBottom(proxy, animated: false)
                            }
                        }
                        .onChange(of: viewModel.isTyping) { _ in
                            DispatchQueue.main.async {
                                scrollToBottom(proxy, animated: false)
                            }
                        }

                        composer
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(theme.isDarkMode ? Color.white.opacity(0.22) : Color(red: 0.56, green: 0.49, blue: 0.38).opacity(0.22), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            viewModel.start()
            if localKeyMonitor == nil {
                localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard let key = event.charactersIgnoringModifiers?.lowercased() else {
                        return event
                    }

                    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    let ctrlOnly = flags == .control
                    let cmdOnly = flags == .command

                    if ctrlOnly && key == "c" {
                        theme.setVisionMode(!theme.visionModeEnabled)
                        return nil
                    }

                    // Handle synthetic Cmd+V from external dictation tools through responder chain.
                    if cmdOnly && key == "v" {
                        if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) {
                            return nil
                        }

                        // Fallback: directly inject clipboard text into composer state.
                        if pasteFromClipboardFallback() {
                            return nil
                        }
                    }

                    return event
                }
            }
            DispatchQueue.main.async {
                inputFocused = true
            }
        }
        .onDisappear {
            if let monitor = localKeyMonitor {
                NSEvent.removeMonitor(monitor)
                localKeyMonitor = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .floatingChatClearMessages)) { _ in
            viewModel.messages.removeAll()
            viewModel.start()
        }
        .onReceive(NotificationCenter.default.publisher(for: .floatingChatPasteFromClipboard)) { _ in
            _ = pasteFromClipboardFallback()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            DispatchQueue.main.async {
                inputFocused = true
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            Button(action: {
                theme.setVisionMode(!theme.visionModeEnabled)
            }) {
                Image(systemName: theme.visionModeEnabled ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(theme.visionModeEnabled ? .orange : (theme.isDarkMode ? Color.white.opacity(0.7) : Color.black.opacity(0.6)))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)

            TextField(
                "",
                text: $inputText,
                prompt: Text("Ask me anything...")
                    .font(ChorusStyle.mono(15, .regular))
                    .foregroundColor(theme.isDarkMode ? Color.white.opacity(0.45) : Color.black.opacity(0.35))
            )
            .textFieldStyle(.plain)
            .font(ChorusStyle.mono(15, .regular))
            .focused($inputFocused)
            .foregroundColor(theme.isDarkMode ? .white : .black)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .onSubmit {
                sendMessage()
            }

            Button(action: sendMessage) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(.blue)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 8)
        }
        .frame(height: composerHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.isDarkMode ? Color.black.opacity(0.5) : Color(red: 0.961, green: 0.945, blue: 0.922).opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(theme.isDarkMode ? Color.white.opacity(0.2) : Color.black.opacity(0.1), lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(messageBottomAnchor, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(messageBottomAnchor, anchor: .bottom)
        }
    }
    
    private func sendMessage() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        inputText = ""
        viewModel.sendUserMessage(trimmed, includeScreenshot: theme.visionModeEnabled)
        DispatchQueue.main.async {
            inputFocused = true
        }
    }

    private func pasteFromClipboardFallback() -> Bool {
        guard var text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            return false
        }

        // TextField is single-line; normalize transcript line breaks.
        text = text.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if inputText.isEmpty {
            inputText = trimmed
        } else {
            let needsSpace = !(inputText.last?.isWhitespace ?? true)
            inputText += (needsSpace ? " " : "") + trimmed
        }

        inputFocused = true
        return true
    }
}

// MARK: - Typing Indicator
struct TypingIndicator: View {
    @State private var animating = false
    
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(Color.gray)
                    .frame(width: 8, height: 8)
                    .scaleEffect(animating ? 1.0 : 0.5)
                    .animation(
                        .easeInOut(duration: 0.6)
                        .repeatForever()
                        .delay(Double(index) * 0.2),
                        value: animating
                    )
            }
        }
        .onAppear { animating = true }
    }
}

// MARK: - Global Hotkey Handler
var appDelegateInstance: AppDelegate?

func hotkeyCallback(
    _ handler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    appDelegateInstance?.toggleVisibility()
    return noErr
}

// MARK: - Window
final class FloatingChatWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let cmdOnly = flags == .command

            // Intercept synthetic Cmd+V (e.g. from Hearsay) before AppKit beeps.
            if cmdOnly && event.keyCode == UInt16(kVK_ANSI_V) {
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) {
                    return
                }
                NotificationCenter.default.post(name: .floatingChatPasteFromClipboard, object: nil)
                return
            }
        }

        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmdOnly = flags == .command

        if cmdOnly && event.keyCode == UInt16(kVK_ANSI_V) {
            if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) {
                return true
            }
            NotificationCenter.default.post(name: .floatingChatPasteFromClipboard, object: nil)
            return true
        }

        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - App Delegate for Window Configuration
class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var isVisible: Bool = true
    var hotKeyRef: EventHotKeyRef?
    var statusItem: NSStatusItem!
    private var lastForegroundApp: NSRunningApplication?
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        appDelegateInstance = self
        ChorusStyle.registerBundledFonts()
        ThemeManager.shared.syncWithSystemAppearance()
        
        // Create menu bar icon to keep app alive
        setupMenuBar()
        
        // Create the SwiftUI view
        let contentView = ChatOverlayView()
        
        // Window size
        let windowWidth: CGFloat = 440
        let windowHeight: CGFloat = 500
        
        // Create window
        window = FloatingChatWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        
        // Configure window for overlay behavior
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.isMovableByWindowBackground = true
        window.ignoresMouseEvents = false

        // Allow resizing within sensible bounds (Chorus-style)
        window.setContentSize(NSSize(width: windowWidth, height: windowHeight))
        window.contentMinSize = NSSize(width: 400, height: 440)
        window.contentMaxSize = NSSize(width: 960, height: 1000)
        window.delegate = self
        
        // Enable layer-backing for smoother compositing
        window.contentView?.wantsLayer = true
        window.contentView?.layerContentsRedrawPolicy = .onSetNeedsDisplay
        
        // Set SwiftUI content
        window.contentView = NSHostingView(rootView: contentView)

        // Spawn on bottom-right (visible area)
        positionWindowBottomRight()

        // Bring app/window front so text fields can receive keyboard input
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeMain()
        clampWindowToVisibleFrame()
        
        // Setup global hotkey (Cmd+I) using Carbon API
        setupCarbonHotkey()
    }
    
    func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "bubble.left.fill", accessibilityDescription: "Chat")
        }
        
        let menu = NSMenu()

        let toggleItem = NSMenuItem(title: "Toggle (⌘I)", action: #selector(toggleFromMenu), keyEquivalent: "i")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let moveItem = NSMenuItem(title: "Move to Bottom Right", action: #selector(moveToBottomRight), keyEquivalent: "")
        moveItem.target = self
        menu.addItem(moveItem)

        let clearItem = NSMenuItem(title: "Clear Messages", action: #selector(clearMessages), keyEquivalent: "k")
        clearItem.target = self
        menu.addItem(clearItem)

        menu.addItem(NSMenuItem.separator())

        let modelItem = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
        let modelMenu = NSMenu()

        let gptItem = NSMenuItem(title: "GPT-5.3 Codex Spark", action: #selector(selectGPTCodexSpark), keyEquivalent: "")
        gptItem.target = self
        gptItem.state = ThemeManager.shared.selectedModel == "gpt-5.3-codex-spark" ? .on : .off
        modelMenu.addItem(gptItem)

        let haikuItem = NSMenuItem(title: "Claude Haiku 4.5", action: #selector(selectClaudeHaiku), keyEquivalent: "")
        haikuItem.target = self
        haikuItem.state = ThemeManager.shared.selectedModel == "claude-haiku-4-5" ? .on : .off
        modelMenu.addItem(haikuItem)

        modelItem.submenu = modelMenu
        menu.addItem(modelItem)

        let thinkingItem = NSMenuItem(title: "Thinking", action: nil, keyEquivalent: "")
        let thinkingMenu = NSMenu()

        let thinkingOff = NSMenuItem(title: "Off (fast)", action: #selector(setThinkingOff), keyEquivalent: "")
        thinkingOff.target = self
        thinkingOff.state = ThemeManager.shared.thinkingLevel == "off" ? .on : .off

        let thinkingLow = NSMenuItem(title: "Low", action: #selector(setThinkingLow), keyEquivalent: "")
        thinkingLow.target = self
        thinkingLow.state = ThemeManager.shared.thinkingLevel == "low" ? .on : .off

        thinkingMenu.addItem(thinkingOff)
        thinkingMenu.addItem(thinkingLow)
        thinkingItem.submenu = thinkingMenu
        menu.addItem(thinkingItem)

        let sizeItem = NSMenuItem(title: "Window Size", action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()

        let smallItem = NSMenuItem(title: "Small", action: #selector(setSizeSmall), keyEquivalent: "1")
        smallItem.target = self
        let mediumItem = NSMenuItem(title: "Medium", action: #selector(setSizeMedium), keyEquivalent: "2")
        mediumItem.target = self
        let largeItem = NSMenuItem(title: "Large", action: #selector(setSizeLarge), keyEquivalent: "3")
        largeItem.target = self

        sizeMenu.addItem(smallItem)
        sizeMenu.addItem(mediumItem)
        sizeMenu.addItem(largeItem)
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        menu.addItem(NSMenuItem.separator())

        let systemThemeItem = NSMenuItem(title: "Theme: Follow System", action: nil, keyEquivalent: "")
        systemThemeItem.isEnabled = false
        menu.addItem(systemThemeItem)

        let visionItem = NSMenuItem(title: "Vision Mode (⌃C)", action: #selector(toggleVisionMode), keyEquivalent: "")
        visionItem.target = self
        visionItem.state = ThemeManager.shared.visionModeEnabled ? .on : .off
        menu.addItem(visionItem)

        let pluginsItem = NSMenuItem(title: "Plugins (extensions/skills/themes)", action: #selector(togglePlugins), keyEquivalent: "")
        pluginsItem.target = self
        pluginsItem.state = ThemeManager.shared.pluginsEnabled ? .on : .off
        menu.addItem(pluginsItem)

        let memoryItem = NSMenuItem(title: "Session Memory (slower)", action: #selector(toggleSessionMemory), keyEquivalent: "")
        memoryItem.target = self
        memoryItem.state = ThemeManager.shared.useSessionMemory ? .on : .off
        menu.addItem(memoryItem)

        let vibrancyItem = NSMenuItem(title: "Vibrancy", action: #selector(toggleVibrancy), keyEquivalent: "v")
        vibrancyItem.target = self
        vibrancyItem.state = ThemeManager.shared.useVibrancy ? .on : .off
        menu.addItem(vibrancyItem)
        
        menu.addItem(NSMenuItem.separator())

        let perfItem = NSMenuItem(title: "Open Performance Log", action: #selector(openPerformanceLog), keyEquivalent: "")
        perfItem.target = self
        menu.addItem(perfItem)

        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }
    
    @objc func toggleFromMenu() {
        toggleVisibility()
    }

    @objc func moveToBottomRight() {
        positionWindowBottomRight()
        clampWindowToVisibleFrame()
    }

    @objc func clearMessages() {
        NotificationCenter.default.post(name: .floatingChatClearMessages, object: nil)
    }
    
    @objc func toggleVisionMode() {
        ThemeManager.shared.setVisionMode(!ThemeManager.shared.visionModeEnabled)
        if let menu = statusItem.menu,
           let visionItem = menu.item(withTitle: "Vision Mode (⌃C)") {
            visionItem.state = ThemeManager.shared.visionModeEnabled ? .on : .off
        }
    }

    @objc func toggleVibrancy() {
        ThemeManager.shared.useVibrancy.toggle()
        // Update menu item state
        if let menu = statusItem.menu,
           let vibrancyItem = menu.item(withTitle: "Vibrancy") {
            vibrancyItem.state = ThemeManager.shared.useVibrancy ? .on : .off
        }
    }

    @objc func togglePlugins() {
        ThemeManager.shared.setPluginsEnabled(!ThemeManager.shared.pluginsEnabled)
        PiAgentManager.shared.invalidateRPCProcess()
        if let menu = statusItem.menu,
           let pluginsItem = menu.item(withTitle: "Plugins (extensions/skills/themes)") {
            pluginsItem.state = ThemeManager.shared.pluginsEnabled ? .on : .off
        }
    }

    @objc func toggleSessionMemory() {
        ThemeManager.shared.setSessionMemory(!ThemeManager.shared.useSessionMemory)
        PiAgentManager.shared.invalidateRPCProcess()
        if let menu = statusItem.menu,
           let memoryItem = menu.item(withTitle: "Session Memory (slower)") {
            memoryItem.state = ThemeManager.shared.useSessionMemory ? .on : .off
        }
    }

    @objc func selectGPTCodexSpark() {
        ThemeManager.shared.setModel(provider: "openai-codex", model: "gpt-5.3-codex-spark")
        PiAgentManager.shared.invalidateRPCProcess()
        updateModelMenuState()
    }

    @objc func selectClaudeHaiku() {
        ThemeManager.shared.setModel(provider: "anthropic", model: "claude-haiku-4-5")
        PiAgentManager.shared.invalidateRPCProcess()
        updateModelMenuState()
    }

    @objc func setThinkingOff() {
        ThemeManager.shared.setThinkingLevel("off")
        PiAgentManager.shared.invalidateRPCProcess()
        updateThinkingMenuState()
    }

    @objc func setThinkingLow() {
        ThemeManager.shared.setThinkingLevel("low")
        PiAgentManager.shared.invalidateRPCProcess()
        updateThinkingMenuState()
    }

    @objc func setSizeSmall() {
        resizeWindow(to: NSSize(width: 440, height: 500))
    }

    @objc func setSizeMedium() {
        resizeWindow(to: NSSize(width: 560, height: 620))
    }

    @objc func setSizeLarge() {
        resizeWindow(to: NSSize(width: 700, height: 760))
    }

    @objc func openPerformanceLog() {
        let url = URL(fileURLWithPath: "/tmp/floatingchat-perf.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? "No performance entries yet. Send a message first.\n".write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(url)
    }

    private func resizeWindow(to size: NSSize) {
        guard let window else { return }
        var frame = window.frame
        frame.size = size
        window.setFrame(frame, display: true, animate: true)
        clampWindowToVisibleFrame()
    }

    private func updateModelMenuState() {
        guard let menu = statusItem.menu,
              let modelMenu = menu.item(withTitle: "Model")?.submenu else { return }

        modelMenu.item(withTitle: "GPT-5.3 Codex Spark")?.state =
            ThemeManager.shared.selectedModel == "gpt-5.3-codex-spark" ? .on : .off
        modelMenu.item(withTitle: "Claude Haiku 4.5")?.state =
            ThemeManager.shared.selectedModel == "claude-haiku-4-5" ? .on : .off
    }

    private func updateThinkingMenuState() {
        guard let menu = statusItem.menu,
              let thinkingMenu = menu.item(withTitle: "Thinking")?.submenu else { return }

        thinkingMenu.item(withTitle: "Off (fast)")?.state = ThemeManager.shared.thinkingLevel == "off" ? .on : .off
        thinkingMenu.item(withTitle: "Low")?.state = ThemeManager.shared.thinkingLevel == "low" ? .on : .off
    }
    
    func setupCarbonHotkey() {
        // Register hotkey event handler
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        
        InstallEventHandler(
            GetApplicationEventTarget(),
            hotkeyCallback,
            1,
            &eventType,
            nil,
            nil
        )
        
        // Register Cmd+I hotkey
        // 'i' key = 34, Cmd = cmdKey (256)
        let hotkeyID = EventHotKeyID(signature: OSType(0x4649_5348), id: 1) // "FISH" signature
        
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_I),
            UInt32(cmdKey),
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        
        if status != noErr {
            print("Failed to register hotkey: \(status)")
        } else {
            print("Hotkey Cmd+I registered successfully")
        }
    }
    
    func toggleVisibility() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.isVisible {
                let appWasActive = NSApp.isActive
                self.window.orderOut(nil)
                self.isVisible = false

                if appWasActive {
                    self.restorePreviousAppFocus()
                }
            } else {
                self.captureForegroundAppForRestore()
                NSApp.activate(ignoringOtherApps: true)
                self.clampWindowToVisibleFrame()
                self.window.makeKeyAndOrderFront(nil)
                self.window.makeMain()
                self.isVisible = true
            }
        }
    }

    private func captureForegroundAppForRestore() {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return }
        let myPid = ProcessInfo.processInfo.processIdentifier
        guard frontmost.processIdentifier != myPid else { return }
        lastForegroundApp = frontmost
    }

    private func restorePreviousAppFocus() {
        guard let app = lastForegroundApp, !app.isTerminated else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            _ = app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
        }
    }

    func windowDidMove(_ notification: Notification) {
        clampWindowToVisibleFrame()
    }

    func windowDidResize(_ notification: Notification) {
        clampWindowToVisibleFrame()
    }

    private func positionWindowBottomRight(margin: CGFloat = 12) {
        guard let targetWindow = window else { return }
        guard let screen = targetWindow.screen ?? NSScreen.main else { return }

        let visible = screen.visibleFrame
        var frame = targetWindow.frame
        frame.origin.x = visible.maxX - frame.width - margin
        frame.origin.y = visible.minY + margin
        targetWindow.setFrameOrigin(frame.origin)
    }

    private func clampWindowToVisibleFrame() {
        guard let targetWindow = window else { return }
        guard let screen = targetWindow.screen ?? NSScreen.main else { return }

        let visible = screen.visibleFrame
        var frame = targetWindow.frame

        if frame.width > visible.width {
            frame.size.width = visible.width
        }

        if frame.height > visible.height {
            frame.size.height = visible.height
        }

        if frame.minX < visible.minX {
            frame.origin.x = visible.minX
        }
        if frame.maxX > visible.maxX {
            frame.origin.x = visible.maxX - frame.width
        }
        if frame.minY < visible.minY {
            frame.origin.y = visible.minY
        }
        if frame.maxY > visible.maxY {
            frame.origin.y = visible.maxY - frame.height
        }

        if frame != targetWindow.frame {
            targetWindow.setFrame(frame, display: true)
        }
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false  // Keep running with menu bar icon
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        if let hotKeyRef = hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
    }
}

// MARK: - Main Entry Point
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // No dock icon
app.run()
