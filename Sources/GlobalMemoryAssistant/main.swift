import AppKit
import AVFoundation
import Combine
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import Security
import SwiftUI
import UniformTypeIdentifiers

struct MemoryWindowSnapshot: Codable, Identifiable {
    var id: String
    var windowID: UInt32
    var appName: String
    var bundleIdentifier: String?
    var title: String
    var frame: SnapshotRect
    var imagePath: String
    var aiSummary: String?
}

struct MemoryMoment: Codable, Identifiable {
    let id: String
    let createdAt: Date
    let mode: String
    let topic: String
    let summary: String
    let tags: [String]
    let frontmostApplication: String?
    let runningApplications: [String]
    let displaySnapshotPaths: [String]
    var windowSnapshots: [MemoryWindowSnapshot]
    let liveFramePaths: [String]
    let liveGIFPath: String?
    let audioClipPath: String?
    let durationSeconds: Double
    var aiSummary: String?
    var contentGroup: String?
    var contentGroupReason: String?
}

struct SnapshotRect: Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        x = rect.origin.x
        y = rect.origin.y
        width = rect.width
        height = rect.height
    }
}

enum MemoryContentGroup {
    static let all = "all"
    static let ungrouped = "ungrouped"
    static let social = "social"
    static let video = "video"
    static let coding = "coding"
    static let documents = "documents"
    static let finance = "finance"
    static let shopping = "shopping"
    static let learning = "learning"
    static let design = "design"
    static let meetings = "meetings"
    static let other = "other"

    static let concreteGroups = [
        social,
        video,
        coding,
        documents,
        finance,
        shopping,
        learning,
        design,
        meetings,
        other,
    ]

    static func label(for id: String) -> String {
        switch id {
        case all: return "All"
        case ungrouped: return "Ungrouped"
        case social: return "Social"
        case video: return "Video"
        case coding: return "Coding"
        case documents: return "Documents"
        case finance: return "Finance"
        case shopping: return "Shopping"
        case learning: return "Learning"
        case design: return "Design"
        case meetings: return "Meetings"
        default: return "Other"
        }
    }

    static func icon(for id: String) -> String {
        switch id {
        case all: return "square.grid.2x2"
        case ungrouped: return "tray"
        case social: return "person.2"
        case video: return "play.rectangle"
        case coding: return "chevron.left.forwardslash.chevron.right"
        case documents: return "doc.text"
        case finance: return "creditcard"
        case shopping: return "cart"
        case learning: return "book"
        case design: return "paintpalette"
        case meetings: return "video.bubble"
        default: return "sparkles"
        }
    }

    static func normalized(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let value = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
        if concreteGroups.contains(value) {
            return value
        }
        if value.contains("social") || value.contains("twitter") || value.contains("weibo") {
            return social
        }
        if value.contains("video") || value.contains("youtube") || value.contains("bilibili") {
            return video
        }
        if value.contains("code") || value.contains("developer") {
            return coding
        }
        if value.contains("doc") || value.contains("contract") || value.contains("pdf") {
            return documents
        }
        return nil
    }
}

enum WindowContextClassifier {
    static func isForeground(_ snapshot: MemoryWindowSnapshot, in moment: MemoryMoment) -> Bool {
        guard let frontmost = moment.frontmostApplication?.lowercased(), !frontmost.isEmpty else {
            return false
        }
        return snapshot.appName.lowercased() == frontmost ||
            snapshot.bundleIdentifier?.lowercased().contains(frontmost.replacingOccurrences(of: " ", with: "")) == true
    }

    static func category(for snapshot: MemoryWindowSnapshot) -> String {
        let text = "\(snapshot.appName) \(snapshot.bundleIdentifier ?? "") \(snapshot.title)".lowercased()
        if text.contains("wechat") || text.contains("微信") || text.contains("telegram") || text.contains("slack") || text.contains("discord") || text.contains("messages") {
            return "Communication"
        }
        if text.contains("safari") || text.contains("edge") || text.contains("chrome") || text.contains("browser") || text.contains("浏览器") {
            return "Browser"
        }
        if text.contains("xcode") || text.contains("codex") || text.contains("terminal") || text.contains("warp") || text.contains("github") {
            return "Development"
        }
        if text.contains("word") || text.contains("powerpoint") || text.contains("preview") || text.contains("textedit") || text.contains("访达") || text.contains("finder") {
            return "Documents"
        }
        if text.contains("figma") || text.contains("affine") || text.contains("craft") {
            return "Creation"
        }
        if text.contains("music") || text.contains("spotify") || text.contains("meeting") || text.contains("腾讯会议") || text.contains("youtube") || text.contains("bilibili") {
            return "Media & Meetings"
        }
        return "Other Context"
    }
}

struct RuntimeError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

enum BuildInfo {
    static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Global Memory Assistant"
    }

    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "local.global-memory-assistant.dev"
    }
}

@MainActor
final class AppState: ObservableObject {
    enum CaptureState: Equatable {
        case idle
        case arming
        case capturingShort
        case recordingLong(startedAt: Date)
        case saving
        case failed(String)

        var label: String {
            switch self {
            case .idle:
                return "Ready"
            case .arming:
                return "Release for snapshot, hold for voice memory"
            case .capturingShort:
                return "Capturing 3s memory"
            case .recordingLong:
                return "Recording until release"
            case .saving:
                return "Saving memory"
            case let .failed(message):
                return message
            }
        }
    }

    @Published var moments: [MemoryMoment] = []
    @Published var selectedIDs: Set<String> = []
    @Published var captureState: CaptureState = .idle
    @Published var chatMessages: [String] = [
        "Select memories and ask for a local summary, or press Enrich with AI after saving your OpenAI key.",
    ]
    @Published var prompt: String = ""
    @Published var model: String = UserDefaults.standard.string(forKey: "OpenAIModel") ?? "gpt-4.1-mini"
    @Published var apiKeyAvailable: Bool = false
    @Published var statusNote: String = ""
    @Published var selectedContentGroup: String = MemoryContentGroup.all

    let store = MemoryStore()
    private let hotkeyMonitor = HotkeyMonitor()
    private let captureService = CaptureService()
    private let audioRecorder = AudioRecorder()
    private let captureHUD = CaptureHUD()
    private var longPressTask: Task<Void, Never>?
    private var longFrameTask: Task<[CGImage], Never>?
    private var pressBeganAt: Date?
    private var suppressNextHotkeyReleaseCapture = false
    private var enrichingMemoryIDs = Set<String>()
    private var groupingMemoryIDs = Set<String>()
    private var cachedOpenAIKey: String?

    func boot() {
        moments = store.load()
        if selectedIDs.isEmpty, let first = moments.first {
            selectedIDs = [first.id]
        }
        cachedOpenAIKey = KeychainStore.readOpenAIKey(allowUserPrompt: false)
        apiKeyAvailable = cachedOpenAIKey != nil || KeychainStore.hasOpenAIKey()
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        hotkeyMonitor.start { [weak self] event in
            Task { @MainActor in
                self?.handleHotkey(event)
            }
        }
        if !hotkeyMonitor.isRunning {
            statusNote = "Fn + Control needs Input Monitoring and Accessibility for \(BuildInfo.displayName). Grant them, then relaunch this build."
        } else {
            statusNote = "Running \(BuildInfo.displayName) (\(BuildInfo.bundleIdentifier))."
        }
        classifyUngroupedMemories()
    }

    func requestScreenPermission() {
        Task {
            _ = await ensureScreenRecordingPermission(openSettingsOnFailure: true)
        }
    }

    func captureNow() {
        guard case .idle = captureState else { return }
        captureShortMoment()
    }

    func saveOpenAIKey(_ key: String, model: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            do {
                try KeychainStore.saveOpenAIKey(trimmed)
                cachedOpenAIKey = trimmed
                apiKeyAvailable = true
            } catch {
                statusNote = "Keychain save failed: \(error.localizedDescription)"
            }
        }
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? self.model : model
        UserDefaults.standard.set(self.model, forKey: "OpenAIModel")
        classifyUngroupedMemories()
    }

    func importKeyFromEnvironment() {
        let envKey = ProcessInfo.processInfo.environment["OPENAI_API_KEY"] ?? ""
        guard !envKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusNote = "OPENAI_API_KEY was not found in this process environment."
            return
        }
        saveOpenAIKey(envKey, model: model)
        statusNote = "Imported OPENAI_API_KEY into Keychain."
    }

    func sendPrompt() {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        prompt = ""

        let selected = selectedMoments()
        chatMessages.append("You: \(trimmed)")
        guard !selected.isEmpty else {
            chatMessages.append("Assistant: Select one or more memory tiles first.")
            return
        }

        let lines = selected.map { moment in
            "- \(moment.topic): \(moment.summary)"
        }.joined(separator: "\n")
        chatMessages.append("Assistant: I found \(selected.count) selected memories.\n\(lines)")
    }

    func selectMemory(_ id: String) {
        selectedIDs = [id]
        autoEnrichMemory(id)
    }

    func filteredMoments() -> [MemoryMoment] {
        switch selectedContentGroup {
        case MemoryContentGroup.all:
            return moments
        case MemoryContentGroup.ungrouped:
            return moments.filter { $0.contentGroup == nil }
        default:
            return moments.filter { $0.contentGroup == selectedContentGroup }
        }
    }

    func contentGroupCount(_ group: String) -> Int {
        switch group {
        case MemoryContentGroup.all:
            return moments.count
        case MemoryContentGroup.ungrouped:
            return moments.filter { $0.contentGroup == nil }.count
        default:
            return moments.filter { $0.contentGroup == group }.count
        }
    }

    func visibleContentFilters() -> [String] {
        var filters = [MemoryContentGroup.all]
        if contentGroupCount(MemoryContentGroup.ungrouped) > 0 {
            filters.append(MemoryContentGroup.ungrouped)
        }
        filters += MemoryContentGroup.concreteGroups.filter { contentGroupCount($0) > 0 }
        return filters
    }

    private func classifyUngroupedMemories() {
        for moment in moments where moment.contentGroup == nil {
            classifyMemoryContent(moment.id)
        }
    }

    private func classifyMemoryContent(_ id: String) {
        guard !groupingMemoryIDs.contains(id),
              let momentIndex = moments.firstIndex(where: { $0.id == id }),
              moments[momentIndex].contentGroup == nil
        else { return }

        groupingMemoryIDs.insert(id)
        let client = cachedOpenAIKey.map { OpenAIClient(apiKey: $0, model: model) }
        Task {
            defer { groupingMemoryIDs.remove(id) }
            guard let currentIndex = moments.firstIndex(where: { $0.id == id }) else { return }
            let currentMoment = moments[currentIndex]
            let localGroup = MemoryLocalContentClassifier.classify(currentMoment)
            var group = localGroup.group
            var reason = localGroup.reason

            if let client {
                do {
                    let aiResult = try await client.classifyContentGroup(moment: currentMoment)
                    group = aiResult.group
                    reason = aiResult.reason
                } catch {
                    reason = "\(reason) AI grouping skipped: \(error.localizedDescription)"
                }
            }

            guard let latestIndex = moments.firstIndex(where: { $0.id == id }),
                  moments[latestIndex].contentGroup == nil
            else { return }
            moments[latestIndex].contentGroup = group
            moments[latestIndex].contentGroupReason = reason
            store.save(moments)
        }
    }

    func autoEnrichMemory(_ id: String) {
        guard !enrichingMemoryIDs.contains(id),
              let momentIndex = moments.firstIndex(where: { $0.id == id })
        else { return }
        guard let apiKey = cachedOpenAIKey else {
            statusNote = "OpenAI key is not loaded. Save it once in Settings to enable auto-enrichment."
            chatMessages.append("Assistant: Open Settings and save/import your OpenAI API key once before auto-enrichment.")
            return
        }

        let client = OpenAIClient(apiKey: apiKey, model: model)
        enrichingMemoryIDs.insert(id)
        captureState = .saving
        statusNote = "Enriching selected memory and \(moments[momentIndex].windowSnapshots.count) windows..."
        Task {
            defer {
                enrichingMemoryIDs.remove(id)
                captureState = .idle
            }

            guard let currentMomentIndex = moments.firstIndex(where: { $0.id == id }) else { return }

            if moments[currentMomentIndex].aiSummary == nil {
                do {
                    let summary = try await client.summarize(moment: moments[currentMomentIndex])
                    moments[currentMomentIndex].aiSummary = summary
                    chatMessages.append("AI memory: \(summary)")
                    store.save(moments)
                } catch {
                    chatMessages.append("AI memory error: \(error.localizedDescription)")
                }
            }

            for windowIndex in moments[currentMomentIndex].windowSnapshots.indices {
                guard moments[currentMomentIndex].windowSnapshots[windowIndex].aiSummary == nil else { continue }
                let snapshot = moments[currentMomentIndex].windowSnapshots[windowIndex]
                do {
                    let summary = try await client.summarize(window: snapshot, in: moments[currentMomentIndex])
                    moments[currentMomentIndex].windowSnapshots[windowIndex].aiSummary = summary
                    chatMessages.append("AI window - \(snapshot.appName): \(summary)")
                    store.save(moments)
                } catch {
                    chatMessages.append("AI window error - \(snapshot.appName): \(error.localizedDescription)")
                }
            }
            statusNote = "Auto-enrichment complete."
        }
    }

    func enrichWindow(memoryID: String, windowID: String) {
        guard let momentIndex = moments.firstIndex(where: { $0.id == memoryID }),
              let windowIndex = moments[momentIndex].windowSnapshots.firstIndex(where: { $0.id == windowID })
        else { return }
        guard let apiKey = cachedOpenAIKey else {
            chatMessages.append("Assistant: Open Settings and save/import your OpenAI API key once first.")
            return
        }

        let client = OpenAIClient(apiKey: apiKey, model: model)
        captureState = .saving
        Task {
            let snapshot = moments[momentIndex].windowSnapshots[windowIndex]
            do {
                let summary = try await client.summarize(window: snapshot, in: moments[momentIndex])
                moments[momentIndex].windowSnapshots[windowIndex].aiSummary = summary
                store.save(moments)
                chatMessages.append("AI window - \(snapshot.appName): \(summary)")
            } catch {
                chatMessages.append("AI window error - \(snapshot.appName): \(error.localizedDescription)")
            }
            captureState = .idle
        }
    }

    func revealSelectedMemory() {
        guard let moment = moments.first(where: { selectedIDs.contains($0.id) }) else { return }
        let path = moment.displaySnapshotPaths.first
            ?? moment.liveGIFPath
            ?? moment.windowSnapshots.first?.imagePath
        guard let path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func selectedMoments() -> [MemoryMoment] {
        moments.filter { selectedIDs.contains($0.id) }
    }

    private func handleHotkey(_ event: HotkeyMonitor.Event) {
        switch event {
        case .pressed:
            guard pressBeganAt == nil else { return }
            pressBeganAt = Date()
            captureState = .arming
            longPressTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await self?.beginLongRecordingIfStillPressed()
            }
        case .released:
            let startedAt = pressBeganAt
            pressBeganAt = nil
            longPressTask?.cancel()
            longPressTask = nil
            if suppressNextHotkeyReleaseCapture {
                suppressNextHotkeyReleaseCapture = false
                return
            }
            if case .recordingLong = captureState {
                finishLongRecording(startedAt: startedAt ?? Date())
            } else {
                captureShortMoment()
            }
        }
    }

    private func beginLongRecordingIfStillPressed() async {
        guard pressBeganAt != nil else { return }
        guard await ensureScreenRecordingPermission(openSettingsOnFailure: true) else {
            pressBeganAt = nil
            suppressNextHotkeyReleaseCapture = true
            captureState = .idle
            return
        }
        captureState = .recordingLong(startedAt: Date())
        captureHUD.show(title: "Recording memory", detail: "Hold Fn + Control. Release to save.", progress: nil)
        longFrameTask = Task.detached(priority: .userInitiated) { [captureService] in
            await captureService.captureFramesUntilCancelled()
        }
        do {
            try await audioRecorder.start()
        } catch {
            statusNote = "Voice clip skipped: \(error.localizedDescription)"
        }
    }

    private func captureShortMoment() {
        guard case .arming = captureState else {
            guard case .idle = captureState else { return }
            captureState = .capturingShort
            runShortCapture()
            return
        }
        captureState = .capturingShort
        runShortCapture()
    }

    private func runShortCapture() {
        Task {
            do {
                guard await ensureScreenRecordingPermission(openSettingsOnFailure: true) else {
                    captureState = .idle
                    return
                }
                captureHUD.show(title: "Capturing memory", detail: "0 / 15 frames", progress: 0)
                let moment = try await captureService.captureMoment(
                    mode: "short",
                    durationSeconds: 3,
                    liveFrames: nil,
                    audioClipURL: nil,
                    progress: { [weak self] progress, detail in
                        Task { @MainActor in
                            self?.captureHUD.update(detail: detail, progress: progress)
                        }
                    }
                )
                moments.insert(moment, at: 0)
                selectedIDs = [moment.id]
                store.save(moments)
                classifyMemoryContent(moment.id)
                chatMessages.append("Assistant: Saved memory \(moment.topic). It is selected in the gallery.")
                captureState = .idle
                captureHUD.showSuccess("Memory saved")
                autoEnrichMemory(moment.id)
            } catch {
                captureState = .failed(error.localizedDescription)
                chatMessages.append("Capture failed: \(error.localizedDescription)")
                captureHUD.showError(error.localizedDescription)
            }
        }
    }

    private func ensureScreenRecordingPermission(openSettingsOnFailure: Bool) async -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }

        captureHUD.show(
            title: "Screen Recording needed",
            detail: "Allow access for \(BuildInfo.displayName) to capture memories.",
            progress: nil
        )
        statusNote = "Screen Recording permission is required."
        _ = CGRequestScreenCaptureAccess()
        try? await Task.sleep(nanoseconds: 700_000_000)

        if CGPreflightScreenCaptureAccess() {
            statusNote = "Screen Recording permission granted."
            captureHUD.showSuccess("Permission granted")
            return true
        }

        let detail = "Enable \(BuildInfo.displayName) in Screen Recording, then try Capture again."
        statusNote = detail
        captureHUD.showError(detail)
        if openSettingsOnFailure {
            openPrivacyPane("Privacy_ScreenCapture")
        }
        return false
    }

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func finishLongRecording(startedAt: Date) {
        captureState = .saving
        captureHUD.update(detail: "Saving memory", progress: nil)
        longFrameTask?.cancel()
        let frameTask = longFrameTask
        longFrameTask = nil
        Task {
            let audioURL = await audioRecorder.stop()
            let frames: [CGImage]
            if let frameTask {
                frames = await frameTask.value
            } else {
                frames = []
            }
            do {
                let moment = try await captureService.captureMoment(
                    mode: "long",
                    durationSeconds: max(1, Date().timeIntervalSince(startedAt)),
                    liveFrames: frames,
                    audioClipURL: audioURL,
                    progress: nil
                )
                moments.insert(moment, at: 0)
                selectedIDs = [moment.id]
                store.save(moments)
                classifyMemoryContent(moment.id)
                chatMessages.append("Assistant: Saved recording \(moment.topic). It is selected in the gallery.")
                captureState = .idle
                captureHUD.showSuccess("Memory saved")
                autoEnrichMemory(moment.id)
            } catch {
                captureState = .failed(error.localizedDescription)
                chatMessages.append("Capture failed: \(error.localizedDescription)")
                captureHUD.showError(error.localizedDescription)
            }
        }
    }
}

@MainActor
final class CaptureHUD {
    private var window: NSPanel?
    private var titleField: NSTextField?
    private var detailField: NSTextField?
    private var progressIndicator: NSProgressIndicator?
    private var dismissWorkItem: DispatchWorkItem?

    func show(title: String, detail: String, progress: Double?) {
        dismissWorkItem?.cancel()
        let panel = window ?? makeWindow()
        titleField?.stringValue = title
        update(detail: detail, progress: progress)
        position(panel)
        panel.orderFrontRegardless()
    }

    func update(detail: String, progress: Double?) {
        detailField?.stringValue = detail
        if let progress {
            progressIndicator?.isIndeterminate = false
            progressIndicator?.doubleValue = max(0, min(1, progress)) * 100
        } else {
            progressIndicator?.isIndeterminate = true
            progressIndicator?.startAnimation(nil)
        }
    }

    func showSuccess(_ detail: String) {
        titleField?.stringValue = "Done"
        update(detail: detail, progress: 1)
        scheduleDismiss()
    }

    func showError(_ detail: String) {
        titleField?.stringValue = "Capture failed"
        update(detail: detail, progress: 0)
        scheduleDismiss(after: 3)
    }

    private func makeWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 116),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true

        let root = NSVisualEffectView(frame: panel.contentView?.bounds ?? .zero)
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active
        root.wantsLayer = true
        root.layer?.cornerRadius = 18
        root.layer?.cornerCurve = .continuous
        root.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "Capturing memory")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let detail = NSTextField(labelWithString: "0 / 15 frames")
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.translatesAutoresizingMaskIntoConstraints = false

        let progress = NSProgressIndicator()
        progress.minValue = 0
        progress.maxValue = 100
        progress.doubleValue = 0
        progress.controlSize = .small
        progress.style = .bar
        progress.translatesAutoresizingMaskIntoConstraints = false

        panel.contentView = NSView()
        panel.contentView?.addSubview(root)
        root.addSubview(title)
        root.addSubview(detail)
        root.addSubview(progress)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
            root.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
            root.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),

            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            title.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),

            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),

            progress.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            progress.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 14),
        ])

        titleField = title
        detailField = detail
        progressIndicator = progress
        window = panel
        return panel
    }

    private func position(_ panel: NSPanel) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = panel.frame
        let origin = NSPoint(
            x: screen.midX - frame.width / 2,
            y: screen.maxY - frame.height - 42
        )
        panel.setFrameOrigin(origin)
    }

    private func scheduleDismiss(after delay: TimeInterval = 1.2) {
        dismissWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.window?.orderOut(nil)
        }
        dismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

final class MemoryStore {
    private let rootURL: URL
    private let indexURL: URL

    init(fileManager: FileManager = .default) {
        let baseURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? fileManager.homeDirectoryForCurrentUser
        rootURL = baseURL
            .appendingPathComponent("GlobalMemoryAssistant", isDirectory: true)
        indexURL = rootURL.appendingPathComponent("index.json")
    }

    func directory(for id: String) throws -> URL {
        let url = rootURL.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func load() -> [MemoryMoment] {
        do {
            let data = try Data(contentsOf: indexURL)
            return try JSONDecoder.memory.decode([MemoryMoment].self, from: data)
        } catch {
            return []
        }
    }

    func save(_ moments: [MemoryMoment]) {
        do {
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            let data = try JSONEncoder.memory.encode(moments)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            fputs("Failed to save index: \(error)\n", stderr)
        }
    }
}

final class HotkeyMonitor {
    enum Event {
        case pressed
        case released
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isPressed = false
    private var handler: (@MainActor (Event) -> Void)?

    var isRunning: Bool {
        eventTap != nil
    }

    func start(_ handler: @escaping @MainActor (Event) -> Void) {
        self.handler = handler
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: refcon
        ) else {
            return
        }
        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = monitor.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        monitor.handle(flags: event.flags)
        return Unmanaged.passUnretained(event)
    }

    private func handle(flags: CGEventFlags) {
        let matches = flags.contains(.maskSecondaryFn) && flags.contains(.maskControl)
        if matches, !isPressed {
            isPressed = true
            Task { @MainActor in handler?(.pressed) }
        } else if !matches, isPressed {
            isPressed = false
            Task { @MainActor in handler?(.released) }
        }
    }
}

final class AudioRecorder: NSObject, AVAudioRecorderDelegate {
    private var recorder: AVAudioRecorder?

    func start() async throws {
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            authorized = true
        case .notDetermined:
            authorized = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            authorized = false
        }

        guard authorized else {
            throw RuntimeError("Microphone permission is not granted.")
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("memory-voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.delegate = self
        recorder.record()
        self.recorder = recorder
    }

    func stop() async -> URL? {
        guard let recorder else { return nil }
        recorder.stop()
        self.recorder = nil
        return recorder.url
    }
}

final class CaptureService: @unchecked Sendable {
    private let frameIntervalNanoseconds: UInt64 = 200_000_000
    private let minVisibleWindowSide: CGFloat = 80
    private let minVisibleWindowArea: CGFloat = 12_000
    private let maxVisibleWindowSnapshots = 12
    private let store = MemoryStore()

    func captureMoment(
        mode: String,
        durationSeconds: Double,
        liveFrames: [CGImage]?,
        audioClipURL: URL?,
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> MemoryMoment {
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            throw RuntimeError("Screen Recording permission is required.")
        }

        let id = Self.makeIdentifier()
        let directory = try store.directory(for: id)
        let context = await MainActor.run { MemoryContextSnapshot.current() }
        let frontmostProcessID = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displayPaths = try await captureDisplays(content: content, directory: directory)
        let windows = try await captureWindows(
            content: content,
            directory: directory,
            frontmostProcessID: frontmostProcessID
        )
        let frameImages: [CGImage]
        if let liveFrames {
            frameImages = liveFrames
        } else {
            frameImages = await captureShortFrames(progress: progress)
        }
        let framePaths = try persistLiveFrames(frameImages, directory: directory)
        let gifURL = try? writeAnimatedGIF(framePaths: framePaths, directory: directory)
        let audioURL = try persistAudioClip(audioClipURL, directory: directory)
        let classification = MemoryClassifier.classify(windows: windows, context: context)

        return MemoryMoment(
            id: id,
            createdAt: Date(),
            mode: mode,
            topic: classification.topic,
            summary: classification.summary,
            tags: classification.tags,
            frontmostApplication: context.frontmostApplication,
            runningApplications: context.runningApplications,
            displaySnapshotPaths: displayPaths.map(\.path),
            windowSnapshots: windows,
            liveFramePaths: framePaths.map(\.path),
            liveGIFPath: gifURL?.path,
            audioClipPath: audioURL?.path,
            durationSeconds: durationSeconds,
            aiSummary: nil,
            contentGroup: nil,
            contentGroupReason: nil
        )
    }

    func captureFramesUntilCancelled() async -> [CGImage] {
        var frames: [CGImage] = []
        while !Task.isCancelled {
            if let image = try? await captureMainDisplayFrame() {
                frames.append(image)
            }
            try? await Task.sleep(nanoseconds: frameIntervalNanoseconds)
        }
        return frames
    }

    private func captureShortFrames(progress: (@Sendable (Double, String) -> Void)?) async -> [CGImage] {
        var frames: [CGImage] = []
        for index in 0 ..< 15 {
            if let image = try? await captureMainDisplayFrame() {
                frames.append(image)
            }
            let completed = index + 1
            progress?(Double(completed) / 15, "\(completed) / 15 frames")
            try? await Task.sleep(nanoseconds: frameIntervalNanoseconds)
        }
        return frames
    }

    private func captureDisplays(content: SCShareableContent, directory: URL) async throws -> [URL] {
        var urls: [URL] = []
        for display in content.displays {
            let displayBounds = CGDisplayBounds(display.displayID)
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.showsCursor = true
            config.sourceRect = CGRect(origin: .zero, size: displayBounds.size)
            let pixelSize = Self.pixelSize(for: display.displayID, fallback: CGSize(width: display.width, height: display.height))
            config.width = max(1, Int(pixelSize.width))
            config.height = max(1, Int(pixelSize.height))
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let url = directory.appendingPathComponent("display-\(display.displayID).png")
            try Self.writePNG(image, to: url)
            urls.append(url)
        }
        return urls
    }

    private func captureWindows(
        content: SCShareableContent,
        directory: URL,
        frontmostProcessID: pid_t?
    ) async throws -> [MemoryWindowSnapshot] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let screenCaptureWindowsByID = content.windows.reduce(into: [UInt32: SCWindow]()) { result, window in
            result[window.windowID] = window
        }
        let visibleWindows = visibleWindowCandidates(
            selfPID: selfPID,
            frontmostProcessID: frontmostProcessID
        )
        let windows = visibleWindows
            .compactMap { visibleWindow -> SCWindow? in
                guard let window = screenCaptureWindowsByID[visibleWindow.windowID] else { return nil }
                guard window.owningApplication?.processID != selfPID else { return nil }
                guard window.windowLayer == 0 else { return nil }
                guard window.frame.width >= 80, window.frame.height >= 80 else { return nil }
                guard window.owningApplication != nil else { return nil }
                return window
            }
            .prefix(maxVisibleWindowSnapshots)

        var snapshots: [MemoryWindowSnapshot] = []
        for window in windows {
            do {
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                config.showsCursor = false
                config.width = max(1, Int((window.frame.width * Self.scale(for: window.frame)).rounded()))
                config.height = max(1, Int((window.frame.height * Self.scale(for: window.frame)).rounded()))
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let appName = window.owningApplication?.applicationName ?? "Unknown"
                let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let safeName = "\(window.windowID)-\(appName)"
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                let url = directory.appendingPathComponent("window-\(safeName).png")
                try Self.writePNG(image, to: url)
                snapshots.append(MemoryWindowSnapshot(
                    id: "\(window.windowID)",
                    windowID: window.windowID,
                    appName: appName,
                    bundleIdentifier: window.owningApplication?.bundleIdentifier,
                    title: title,
                    frame: SnapshotRect(window.frame),
                    imagePath: url.path,
                    aiSummary: nil
                ))
            } catch {
                fputs("Window \(window.windowID) skipped: \(error)\n", stderr)
            }
        }
        return snapshots
    }

    private struct VisibleWindowCandidate {
        let windowID: UInt32
        let frame: CGRect
        let visibleBounds: CGRect
        let visibleArea: CGFloat
        let isFrontmostWindow: Bool
    }

    private func visibleWindowCandidates(
        selfPID: pid_t,
        frontmostProcessID: pid_t?
    ) -> [VisibleWindowCandidate] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowInfo = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var upperWindowFrames: [CGRect] = []
        var candidates: [VisibleWindowCandidate] = []
        var didMarkFrontmostWindow = false

        for info in windowInfo {
            guard let windowID = Self.uint32Value(info[kCGWindowNumber as String]),
                  let layer = Self.intValue(info[kCGWindowLayer as String]),
                  let ownerPID = Self.pidValue(info[kCGWindowOwnerPID as String]),
                  let frame = Self.windowBounds(from: info),
                  frame.width >= minVisibleWindowSide,
                  frame.height >= minVisibleWindowSide
            else { continue }

            let visibleRects = Self.visibleParts(of: frame, afterSubtracting: upperWindowFrames)
            let visibleBounds = Self.boundingRect(for: visibleRects)
            let visibleArea = visibleRects.reduce(CGFloat(0)) { $0 + max(0, $1.width) * max(0, $1.height) }
            let isFrontmostWindow = ownerPID == frontmostProcessID && layer == 0 && !didMarkFrontmostWindow

            if isFrontmostWindow {
                didMarkFrontmostWindow = true
            }

            if layer == 0,
               ownerPID != selfPID,
               isFrontmostWindow || Self.isMeaningfullyVisible(
                   visibleBounds: visibleBounds,
                   visibleArea: visibleArea,
                   minSide: minVisibleWindowSide,
                   minArea: minVisibleWindowArea
               ) {
                candidates.append(VisibleWindowCandidate(
                    windowID: windowID,
                    frame: frame,
                    visibleBounds: visibleBounds,
                    visibleArea: visibleArea,
                    isFrontmostWindow: isFrontmostWindow
                ))
            }

            if layer >= 0 {
                upperWindowFrames.append(frame)
            }
        }

        return candidates
    }

    private func captureMainDisplayFrame() async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw RuntimeError("No display is available.")
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.showsCursor = true
        let pixelSize = Self.pixelSize(for: display.displayID, fallback: CGSize(width: display.width, height: display.height))
        let scale = min(1, 1600 / max(pixelSize.width, 1), 1000 / max(pixelSize.height, 1))
        config.width = max(1, Int((pixelSize.width * scale).rounded()))
        config.height = max(1, Int((pixelSize.height * scale).rounded()))
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private func persistLiveFrames(_ frames: [CGImage], directory: URL) throws -> [URL] {
        try frames.enumerated().map { index, image in
            let url = directory.appendingPathComponent(String(format: "live-%03d.jpg", index))
            try Self.writeJPEG(image, to: url, quality: 0.78)
            return url
        }
    }

    private func writeAnimatedGIF(framePaths: [URL], directory: URL) throws -> URL? {
        guard !framePaths.isEmpty else { return nil }
        let url = directory.appendingPathComponent("live.gif")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, framePaths.count, nil) else {
            return nil
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2],
        ] as CFDictionary
        for framePath in framePaths {
            guard let source = CGImageSourceCreateWithURL(framePath as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { continue }
            CGImageDestinationAddImage(destination, image, frameProperties)
        }
        return CGImageDestinationFinalize(destination) ? url : nil
    }

    private func persistAudioClip(_ sourceURL: URL?, directory: URL) throws -> URL? {
        guard let sourceURL else { return nil }
        let targetURL = directory.appendingPathComponent("voice.m4a")
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
        try FileManager.default.moveItem(at: sourceURL, to: targetURL)
        return targetURL
    }

    private static func isMeaningfullyVisible(
        visibleBounds: CGRect,
        visibleArea: CGFloat,
        minSide: CGFloat,
        minArea: CGFloat
    ) -> Bool {
        visibleBounds.width >= minSide &&
            visibleBounds.height >= minSide &&
            visibleArea >= minArea
    }

    private static func visibleParts(of rect: CGRect, afterSubtracting occluders: [CGRect]) -> [CGRect] {
        var visibleRects = [rect]
        for occluder in occluders {
            visibleRects = visibleRects.flatMap { subtract(occluder, from: $0) }
            if visibleRects.isEmpty {
                break
            }
        }
        return visibleRects
    }

    private static func subtract(_ occluder: CGRect, from rect: CGRect) -> [CGRect] {
        let intersection = rect.intersection(occluder)
        guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else {
            return [rect]
        }

        var remaining: [CGRect] = []
        if intersection.minY > rect.minY {
            remaining.append(CGRect(
                x: rect.minX,
                y: rect.minY,
                width: rect.width,
                height: intersection.minY - rect.minY
            ))
        }
        if intersection.maxY < rect.maxY {
            remaining.append(CGRect(
                x: rect.minX,
                y: intersection.maxY,
                width: rect.width,
                height: rect.maxY - intersection.maxY
            ))
        }
        if intersection.minX > rect.minX {
            remaining.append(CGRect(
                x: rect.minX,
                y: intersection.minY,
                width: intersection.minX - rect.minX,
                height: intersection.height
            ))
        }
        if intersection.maxX < rect.maxX {
            remaining.append(CGRect(
                x: intersection.maxX,
                y: intersection.minY,
                width: rect.maxX - intersection.maxX,
                height: intersection.height
            ))
        }
        return remaining.filter { $0.width > 0 && $0.height > 0 }
    }

    private static func boundingRect(for rects: [CGRect]) -> CGRect {
        guard var result = rects.first else { return .null }
        for rect in rects.dropFirst() {
            result = result.union(rect)
        }
        return result
    }

    private static func windowBounds(from info: [String: Any]) -> CGRect? {
        guard let bounds = info[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    private static func uint32Value(_ value: Any?) -> UInt32? {
        if let value = value as? UInt32 { return value }
        if let value = value as? Int { return UInt32(value) }
        if let value = value as? NSNumber { return value.uint32Value }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }

    private static func pidValue(_ value: Any?) -> pid_t? {
        if let value = value as? pid_t { return value }
        if let value = value as? Int { return pid_t(value) }
        if let value = value as? NSNumber { return pid_t(value.intValue) }
        return nil
    }

    private static func makeIdentifier() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
    }

    private static func pixelSize(for displayID: CGDirectDisplayID, fallback: CGSize) -> CGSize {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else { return fallback }
        return CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
    }

    private static func scale(for rect: CGRect) -> CGFloat {
        NSScreen.screens.first { $0.frame.intersects(rect) }?.backingScaleFactor ?? 2
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        try writeImage(image, to: url, type: UTType.png.identifier as CFString, properties: nil)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL, quality: CGFloat) throws {
        try writeImage(
            image,
            to: url,
            type: UTType.jpeg.identifier as CFString,
            properties: [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
    }

    private static func writeImage(_ image: CGImage, to url: URL, type: CFString, properties: CFDictionary?) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            throw RuntimeError("Cannot write image to \(url.path)")
        }
        CGImageDestinationAddImage(destination, image, properties)
        if !CGImageDestinationFinalize(destination) {
            throw RuntimeError("Cannot finalize image at \(url.path)")
        }
    }
}

struct MemoryContextSnapshot {
    let frontmostApplication: String?
    let runningApplications: [String]

    @MainActor
    static func current() -> Self {
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
            .uniqued()
            .sorted()
        return Self(
            frontmostApplication: NSWorkspace.shared.frontmostApplication?.localizedName,
            runningApplications: running
        )
    }
}

enum MemoryClassifier {
    struct Result {
        let topic: String
        let summary: String
        let tags: [String]
    }

    static func classify(windows: [MemoryWindowSnapshot], context: MemoryContextSnapshot) -> Result {
        let text = ([context.frontmostApplication].compactMap { $0 } + windows.flatMap { [$0.appName, $0.title] })
            .joined(separator: " ")
            .lowercased()
        var tags: [String] = []
        if text.contains("calendar") || text.contains("meeting") || text.contains("日历") {
            tags.append("schedule")
        }
        if text.contains("invoice") || text.contains("bill") || text.contains("receipt") || text.contains("账单") {
            tags.append("billing")
        }
        if text.contains("youtube") || text.contains("bilibili") || text.contains("video") {
            tags.append("video")
        }
        if text.contains("github") || text.contains("xcode") || text.contains("pull request") {
            tags.append("development")
        }
        if text.contains("figma") || text.contains("prototype") || text.contains("design") {
            tags.append("design")
        }
        if tags.isEmpty {
            tags.append("workflow")
        }
        let app = context.frontmostApplication ?? windows.first?.appName ?? "Desktop"
        let title = windows.first { !$0.title.isEmpty }?.title
        return Result(
            topic: title.map { "\(app) - \($0)" } ?? "\(app) memory",
            summary: "Captured \(windows.count) visible independent windows, \(context.runningApplications.count) running apps, display screenshots, live frames, and optional voice metadata.",
            tags: tags.uniqued()
        )
    }
}

enum MemoryLocalContentClassifier {
    struct Result {
        let group: String
        let reason: String
    }

    static func classify(_ moment: MemoryMoment) -> Result {
        let text = (
            [
                moment.topic,
                moment.summary,
                moment.aiSummary ?? "",
                moment.frontmostApplication ?? "",
            ] +
            moment.tags +
            moment.windowSnapshots.flatMap { [$0.appName, $0.bundleIdentifier ?? "", $0.title, $0.aiSummary ?? ""] }
        )
        .joined(separator: " ")
        .lowercased()

        if containsAny(text, ["youtube", "youtu.be", "bilibili", "哔哩", "b站", "netflix", "twitch", "video", "直播", "视频", "录像", "movie", "film"]) {
            return Result(group: MemoryContentGroup.video, reason: "Local heuristic detected video or streaming content.")
        }
        if containsAny(text, ["twitter", "x.com", "tweet", "weibo", "微博", "小红书", "xiaohongshu", "instagram", "reddit", "facebook", "threads", "social", "timeline"]) {
            return Result(group: MemoryContentGroup.social, reason: "Local heuristic detected social feed or social platform content.")
        }
        if containsAny(text, ["cursor", "codex", "vscode", "visual studio code", "xcode", "github", "pull request", "terminal", "代码", "编程", "开发"]) {
            return Result(group: MemoryContentGroup.coding, reason: "Local heuristic detected coding or developer workflow content.")
        }
        if containsAny(text, ["contract", "agreement", "合同", "协议", "pdf", "document", "docs", "word", "preview", "文档", "简历", "proposal"]) {
            return Result(group: MemoryContentGroup.documents, reason: "Local heuristic detected document or contract content.")
        }
        if containsAny(text, ["invoice", "receipt", "bill", "账单", "发票", "报销", "bank", "payment", "stripe", "财务"]) {
            return Result(group: MemoryContentGroup.finance, reason: "Local heuristic detected finance, billing, or receipt content.")
        }
        if containsAny(text, ["amazon", "taobao", "淘宝", "京东", "jd.com", "shop", "cart", "order", "购物", "订单"]) {
            return Result(group: MemoryContentGroup.shopping, reason: "Local heuristic detected shopping or order content.")
        }
        if containsAny(text, ["course", "paper", "arxiv", "lecture", "教程", "课程", "论文", "学习"]) {
            return Result(group: MemoryContentGroup.learning, reason: "Local heuristic detected learning or research content.")
        }
        if containsAny(text, ["figma", "prototype", "design", "sketch", "设计", "原型"]) {
            return Result(group: MemoryContentGroup.design, reason: "Local heuristic detected design or prototype content.")
        }
        if containsAny(text, ["zoom", "teams", "meet", "meeting", "腾讯会议", "会议"]) {
            return Result(group: MemoryContentGroup.meetings, reason: "Local heuristic detected meeting or call content.")
        }
        return Result(group: MemoryContentGroup.other, reason: "Local heuristic could not match a more specific content group.")
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }
}

final class KeychainStore {
    private static let service = "local.global-memory-assistant"
    private static let account = "openai-api-key"

    static func readOpenAIKey(allowUserPrompt: Bool = true) -> String? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowUserPrompt {
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        }

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func hasOpenAIKey() -> Bool {
        var query = baseQuery()
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func saveOpenAIKey(_ key: String) throws {
        let data = Data(key.utf8)
        var query = baseQuery()
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecSuccess {
            let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw RuntimeError("SecItemUpdate failed: \(updateStatus)")
            }
        } else {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(query as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw RuntimeError("SecItemAdd failed: \(addStatus)")
            }
        }
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

final class OpenAIClient {
    private let apiKey: String
    private let model: String

    init(apiKey: String, model: String) {
        self.apiKey = apiKey
        self.model = model
    }

    func summarize(moment: MemoryMoment) async throws -> String {
        guard let imagePath = moment.displaySnapshotPaths.first ?? moment.windowSnapshots.first?.imagePath else {
            throw RuntimeError("No image available for AI enrichment.")
        }
        let dataURL = try Self.makeDataURL(from: URL(fileURLWithPath: imagePath))
        let liveFrameDataURLs = try Self.liveFrameDataURLs(for: moment)
        let foregroundWindows = moment.windowSnapshots
            .filter { WindowContextClassifier.isForeground($0, in: moment) }
            .map { "\($0.appName): \($0.title)" }
            .joined(separator: " | ")
        let backgroundGroups = Dictionary(grouping: moment.windowSnapshots.filter { !WindowContextClassifier.isForeground($0, in: moment) }) {
            WindowContextClassifier.category(for: $0)
        }
        let backgroundText = backgroundGroups.keys.sorted().map { category in
            let windows = backgroundGroups[category, default: []]
                .prefix(8)
                .map { "\($0.appName): \($0.title)" }
                .joined(separator: " | ")
            return "\(category): \(windows)"
        }.joined(separator: "\n")
        let captureTime = Self.captureTimeFormatter.string(from: moment.createdAt)
        let contentGroup = moment.contentGroup.map { MemoryContentGroup.label(for: $0) } ?? "未分组"
        let audioText = moment.audioClipPath == nil ? "none" : "attached"
        let prompt = """
        你是一个 macOS 桌面“全局记忆助手”。你的目标不是普通看图描述，而是把这一刻还原成一条以后能被检索、追问、继续加工的记忆条目。

        输入说明：
        - 第 1 张图是用户当时真实看到的全屏截图，包含遮挡关系，是判断用户主要意图的最高优先级证据。
        - 后续图片如果存在，是这 3 秒 Live Frames 的首帧/中帧/尾帧，用来判断视频、页面、任务是否在变化。
        - 窗口元数据只代表当时屏幕上可见的独立窗口。前台窗口是主线，露出的后台窗口只是补充线索。

        判断原则：
        - 先区分“截图中明确可见的事实”和“合理推断”。不能确认的内容请写“无法从截图确认”或“可能是”。
        - 对浏览器不要按浏览器本身分类，要根据内容分类：社交、视频、文档、Coding、购物、财务、学习等。
        - 如果前台是视频/音乐/电影/直播/课程/游戏画面，请尽量识别平台、标题、作者/频道、作品名、当前帧内容、可见字幕/歌词、可能的时间点与检索关键词。
        - 可见歌词、字幕、台词只能摘录很短的一小段，不要补全整段歌词或大段字幕。
        - 如果截图里没有位置、天气、设备外设、播放平台等证据，不要编造；可以在“当时环境”里写缺失或需要权限补全。
        - 后台窗口必须分门别类整理，但只写它们如何帮助理解前台主线。

        请用中文 Markdown 输出，结构固定为：
        ## 帮你总结
        2-4 句话，像“小布记忆”那样直接说这条记忆的核心：用户在看/做什么、为什么值得保存、后续可能怎么检索回来。

        ## 关键还原
        - 内容类型：音乐/视频/社交/文档/Coding/会议/其他，并说明依据
        - 前台内容：应用、页面/窗口、画面主体、可见文字或 UI
        - 用户动作：正在观看、阅读、编辑、对比、搜索、调试、沟通等
        - Live 状态：根据代表帧说明 3 秒内是否有播放/滚动/切换/输入；看不出变化就明确说明

        ## 内容识别
        如果是媒体或网页内容，尽量列出：
        - 平台/来源
        - 标题/作品/页面主题
        - 作者/发布方/频道
        - 可见片段：只摘录一小段可见歌词、字幕或页面关键词
        - 当前进度或时间点：只有能从画面或进度条判断时才写，否则写“无法从截图确认”
        如果不是媒体，就改写成任务对象、关键实体、文档/代码/页面重点。

        ## 后台补充信息
        按类别整理可见后台窗口，例如通讯、浏览器、开发、文档、创作、会议/媒体、其他。每类只写和前台主线有关的线索。

        ## 当时环境
        - 时间：使用本地元数据
        - 前台应用与可见窗口：使用本地元数据
        - 设备/位置/天气/音乐等：只写已知或截图可见内容；未知就写需要额外权限或外部信息补全
        - 状态推测：可以轻微推断用户心境/工作流，但必须基于画面证据，避免过度心理分析

        ## 可检索关键词
        给 8-16 个关键词，包含标题、人名、平台、地点、任务对象、可见短语、应用名、情绪/场景词。用顿号分隔。

        ## 可追问
        给 3 个用户以后可能会问的问题，问题要具体、能把这条记忆找回来。

        本地元数据：
        - 捕获时间：\(captureTime)
        - 当前分组：\(contentGroup)
        - 捕获模式：\(moment.mode)，时长约 \(String(format: "%.1f", moment.durationSeconds)) 秒，Live Frames 数量 \(moment.liveFramePaths.count)
        - 语音 Clip：\(audioText)
        - 前台应用：\(moment.frontmostApplication ?? "unknown")
        - 前台窗口候选：\(foregroundWindows.isEmpty ? "none" : foregroundWindows)
        - 可见后台窗口分类：
        \(backgroundText.isEmpty ? "none" : backgroundText)
        - 正在运行的应用：\(moment.runningApplications.joined(separator: ", "))
        """

        var contentItems: [[String: Any]] = [
            ["type": "input_text", "text": prompt],
            ["type": "input_image", "image_url": dataURL, "detail": "high"],
        ]
        contentItems.append(contentsOf: liveFrameDataURLs.map {
            ["type": "input_image", "image_url": $0, "detail": "low"]
        })

        let body: [String: Any] = [
            "model": model,
            "input": [
                [
                    "role": "user",
                    "content": contentItems,
                ],
            ],
        ]

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown API error"
            throw RuntimeError(message)
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let outputText = object?["output_text"] as? String, !outputText.isEmpty {
            return outputText
        }
        return Self.extractText(from: object?["output"]) ?? "No text returned."
    }

    private static let captureTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    private static func liveFrameDataURLs(for moment: MemoryMoment) throws -> [String] {
        let paths = representativeLiveFramePaths(moment.liveFramePaths)
        return try paths.map { try makeDataURL(from: URL(fileURLWithPath: $0)) }
    }

    private static func representativeLiveFramePaths(_ paths: [String]) -> [String] {
        guard !paths.isEmpty else { return [] }
        let candidateIndices = [0, paths.count / 2, paths.count - 1]
        var seen = Set<Int>()
        return candidateIndices.compactMap { index in
            guard paths.indices.contains(index), seen.insert(index).inserted else { return nil }
            return paths[index]
        }
    }

    func summarize(window: MemoryWindowSnapshot, in moment: MemoryMoment) async throws -> String {
        let dataURL = try Self.makeDataURL(from: URL(fileURLWithPath: window.imagePath))
        let role = WindowContextClassifier.isForeground(window, in: moment) ? "前台主任务窗口" : "后台补充窗口"
        let category = WindowContextClassifier.category(for: window)
        let prompt = """
        你是 macOS 桌面全局记忆助手。请总结这个“独立窗口截图”。

        这个窗口在整条记忆中的角色：\(role)
        分类：\(category)

        如果它是前台主任务窗口，请重点判断用户当时的意图、动作、可见内容和下一步。
        如果它是后台补充窗口，说明它是当时屏幕上露出过的可见后台窗口；请只说明它可能如何补充前台任务，不要把它当作主任务。

        请用中文输出，控制在 4-7 行：
        - 窗口内容是什么
        - 它在这条记忆中的作用
        - 可能有用的检索关键词

        元数据：app=\(window.appName); title=\(window.title); bundle=\(window.bundleIdentifier ?? "unknown"); memory=\(moment.topic); frontmost=\(moment.frontmostApplication ?? "unknown").
        """

        let body: [String: Any] = [
            "model": model,
            "input": [
                [
                    "role": "user",
                    "content": [
                        ["type": "input_text", "text": prompt],
                        ["type": "input_image", "image_url": dataURL, "detail": "low"],
                    ],
                ],
            ],
        ]

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown API error"
            throw RuntimeError(message)
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let outputText = object?["output_text"] as? String, !outputText.isEmpty {
            return outputText
        }
        return Self.extractText(from: object?["output"]) ?? "No text returned."
    }

    func classifyContentGroup(moment: MemoryMoment) async throws -> MemoryLocalContentClassifier.Result {
        guard let imagePath = moment.displaySnapshotPaths.first ?? moment.windowSnapshots.first?.imagePath else {
            throw RuntimeError("No image available for content grouping.")
        }
        let dataURL = try Self.makeDataURL(from: URL(fileURLWithPath: imagePath))
        let allowedGroups = MemoryContentGroup.concreteGroups.joined(separator: ", ")
        let windowText = moment.windowSnapshots
            .prefix(8)
            .map { "\($0.appName): \($0.title)" }
            .joined(separator: " | ")
        let prompt = """
        You classify a macOS memory by what the user is looking at or working on, not by the app category.

        Choose exactly one group from this list:
        \(allowedGroups)

        Rules:
        - Browser content should be grouped by page content. Twitter/X/Weibo/social feeds => social. Bilibili/YouTube/video pages => video.
        - VS Code, Cursor, Codex, terminals, GitHub code review, implementation work => coding.
        - Contracts, PDFs, proposals, articles, office documents, browser-based docs => documents.
        - Bills, receipts, invoices, payments, accounting => finance.
        - Online shopping/product/order pages => shopping.
        - Courses, papers, tutorials, research reading => learning.
        - Figma/prototypes/visual design => design.
        - Zoom/Teams/Tencent Meeting/calls => meetings.
        - Use other only if no group fits.

        Return compact JSON only:
        {"group":"video","reason":"short reason"}

        Metadata:
        topic=\(moment.topic)
        summary=\(moment.summary)
        aiSummary=\(moment.aiSummary ?? "")
        frontmost=\(moment.frontmostApplication ?? "unknown")
        windows=\(windowText)
        tags=\(moment.tags.joined(separator: ", "))
        """

        let body: [String: Any] = [
            "model": model,
            "input": [
                [
                    "role": "user",
                    "content": [
                        ["type": "input_text", "text": prompt],
                        ["type": "input_image", "image_url": dataURL, "detail": "low"],
                    ],
                ],
            ],
        ]

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unknown API error"
            throw RuntimeError(message)
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let output = (object?["output_text"] as? String) ?? Self.extractText(from: object?["output"]) ?? ""
        return Self.parseContentGroupResult(output)
    }

    private static func makeDataURL(from url: URL) throws -> String {
        guard let image = NSImage(contentsOf: url) else {
            throw RuntimeError("Unable to load image for AI enrichment.")
        }
        let targetWidth: CGFloat = 1200
        let scale = min(1, targetWidth / max(image.size.width, 1))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = NSImage(size: size)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        resized.unlockFocus()
        guard let tiff = resized.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72])
        else {
            throw RuntimeError("Unable to encode image for AI enrichment.")
        }
        return "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
    }

    private static func parseContentGroupResult(_ output: String) -> MemoryLocalContentClassifier.Result {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let group = MemoryContentGroup.normalized(json["group"] as? String) {
            return MemoryLocalContentClassifier.Result(
                group: group,
                reason: (json["reason"] as? String)?.nilIfEmpty ?? "AI classified this memory as \(MemoryContentGroup.label(for: group))."
            )
        }

        if let start = trimmed.firstIndex(of: "{"),
           let end = trimmed.lastIndex(of: "}") {
            let jsonText = String(trimmed[start ... end])
            if let data = jsonText.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let group = MemoryContentGroup.normalized(json["group"] as? String) {
                return MemoryLocalContentClassifier.Result(
                    group: group,
                    reason: (json["reason"] as? String)?.nilIfEmpty ?? "AI classified this memory as \(MemoryContentGroup.label(for: group))."
                )
            }
        }

        let group = MemoryContentGroup.normalized(trimmed) ?? MemoryContentGroup.other
        return MemoryLocalContentClassifier.Result(group: group, reason: "AI returned: \(trimmed.prefix(120))")
    }

    private static func extractText(from value: Any?) -> String? {
        if let string = value as? String {
            return string
        }
        if let array = value as? [Any] {
            return array.compactMap { extractText(from: $0) }.joined(separator: "\n").nilIfEmpty
        }
        if let dict = value as? [String: Any] {
            if let text = dict["text"] as? String {
                return text
            }
            return dict.values.compactMap { extractText(from: $0) }.joined(separator: "\n").nilIfEmpty
        }
        return nil
    }
}

struct ContentView: View {
    @ObservedObject var state: AppState
    @State private var showingSettings = false
    @State private var detailMomentID: String?
    @State private var didNavigateManually = false

    private let columns = [
        GridItem(.adaptive(minimum: 260, maximum: 340), spacing: 16),
    ]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let moment = detailMoment {
                MemoryDetailPage(
                    moment: moment,
                    relatedMoments: relatedMoments(for: moment),
                    prompt: $state.prompt,
                    sendPrompt: state.sendPrompt,
                    revealAction: state.revealSelectedMemory,
                    backAction: { detailMomentID = nil }
                )
            } else {
                GalleryHomeView(
                    state: state,
                    openDetail: { id in
                        didNavigateManually = true
                        state.selectMemory(id)
                        detailMomentID = id
                    }
                )
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView(state: state)
                .frame(width: 520)
        }
        .onAppear {
            detailMomentID = nil
            didNavigateManually = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if !didNavigateManually {
                    detailMomentID = nil
                }
            }
        }
    }

    private var selectedMoment: MemoryMoment? {
        state.moments.first { state.selectedIDs.contains($0.id) }
            ?? state.moments.first
    }

    private var detailMoment: MemoryMoment? {
        guard let detailMomentID else { return nil }
        return state.moments.first { $0.id == detailMomentID }
    }

    private var galleryPane: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gallery")
                        .font(.headline)
                    Text("\(state.moments.count) memories saved")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    state.revealSelectedMemory()
                } label: {
                    Label("Reveal", systemImage: "folder")
                }
                .disabled(selectedMoment == nil)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            if state.moments.isEmpty {
                emptyGallery
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(state.moments) { moment in
                            MemoryTile(moment: moment, selected: state.selectedIDs.contains(moment.id))
                                .onTapGesture { state.selectMemory(moment.id) }
                        }
                    }
                    .padding(18)
                }
            }
        }
    }

    private var emptyGallery: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.plus")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("No memories visible yet")
                .font(.title3.bold())
            Text("Press Capture, or press Fn + Control outside the app. Saved memories will appear here as animated tiles.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(action: state.captureNow) {
                Label("Capture 3 seconds now", systemImage: "camera.fill")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var detailAndChatPane: some View {
            VStack(spacing: 0) {
            MemoryDetailView(
                moment: selectedMoment,
                relatedMoments: relatedMoments(for: selectedMoment),
                revealAction: state.revealSelectedMemory
            )
            .frame(minHeight: 430, maxHeight: .infinity)
            Divider()
            chatPane
                .frame(height: 220)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Image(systemName: "rectangle.stack.fill")
                .foregroundStyle(.blue)
                .font(.system(size: 20, weight: .semibold))
            VStack(alignment: .leading, spacing: 2) {
                Text(BuildInfo.displayName)
                    .font(.headline)
                Text("Fn + Control: short press captures 3s, hold records with voice")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(state.captureState.label)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.quaternary, in: Capsule())
            if !state.statusNote.isEmpty {
                Text(state.statusNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 280, alignment: .trailing)
            }
            Button(action: state.captureNow) {
                Label("Capture", systemImage: "camera.fill")
            }
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
            }
            .help("Settings")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var chatPane: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(state.chatMessages.enumerated()), id: \.offset) { _, message in
                        Text(message)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
            }
            Divider()
            HStack(spacing: 8) {
                TextField("Ask about selected memories", text: $state.prompt)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(state.sendPrompt)
                Button(action: state.sendPrompt) {
                    Image(systemName: "paperplane.fill")
                }
                .disabled(state.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12)
        }
    }

    private func relatedMoments(for moment: MemoryMoment?) -> [MemoryMoment] {
        guard let moment else { return [] }
        let foreground = moment.frontmostApplication?.lowercased()
        let tags = Set(moment.tags)
        return state.moments
            .filter { $0.id != moment.id }
            .filter { candidate in
                if let foreground, candidate.frontmostApplication?.lowercased() == foreground {
                    return true
                }
                if !tags.isDisjoint(with: Set(candidate.tags)) {
                    return true
                }
                let apps = Set(moment.windowSnapshots.map(\.appName))
                return !apps.isDisjoint(with: Set(candidate.windowSnapshots.map(\.appName)))
            }
            .prefix(5)
            .map { $0 }
    }
}

struct GalleryHomeView: View {
    @ObservedObject var state: AppState
    let openDetail: (String) -> Void
    @State private var hoveredMomentID: String?

    private let columns = [
        GridItem(.adaptive(minimum: 210, maximum: 280), spacing: 18),
    ]

    var body: some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor)
                .ignoresSafeArea()
            if state.moments.isEmpty {
                emptyGallery
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        galleryTitle
                        contentFilters
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(state.filteredMoments()) { moment in
                                Button {
                                    openDetail(moment.id)
                                } label: {
                                    MemoryCoverTile(
                                        moment: moment,
                                        selected: state.selectedIDs.contains(moment.id),
                                        isHovering: hoveredMomentID == moment.id
                                    )
                                }
                                .buttonStyle(.plain)
                                .background {
                                    HoverTrackingView { hovering in
                                        if hovering {
                                            hoveredMomentID = moment.id
                                        } else if hoveredMomentID == moment.id {
                                            hoveredMomentID = nil
                                        }
                                    }
                                }
                            }
                        }
                        if state.filteredMoments().isEmpty {
                            emptyFilteredGroup
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                }
            }
        }
    }

    private var galleryTitle: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Memory Gallery")
                    .font(.system(size: 28, weight: .bold))
                Text("\(state.filteredMoments().count) of \(state.moments.count) moments, grouped by visible content")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var contentFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.visibleContentFilters(), id: \.self) { group in
                    Button {
                        state.selectedContentGroup = group
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: MemoryContentGroup.icon(for: group))
                            Text(MemoryContentGroup.label(for: group))
                            Text("\(state.contentGroupCount(group))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            state.selectedContentGroup == group ? Color.accentColor.opacity(0.16) : Color(nsColor: .windowBackgroundColor),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule()
                                .stroke(state.selectedContentGroup == group ? Color.accentColor.opacity(0.6) : Color.black.opacity(0.08), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var emptyFilteredGroup: some View {
        VStack(spacing: 10) {
            Image(systemName: MemoryContentGroup.icon(for: state.selectedContentGroup))
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("No \(MemoryContentGroup.label(for: state.selectedContentGroup)) memories")
                .font(.headline)
            Text("New captures start in Gallery and are silently grouped in the background.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    private var emptyGallery: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.badge.plus")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("No memories yet")
                .font(.title3.bold())
            Text("Press Capture, or press Fn + Control outside the app. New moments will land here as stacked covers.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(action: state.captureNow) {
                Label("Capture 3 seconds", systemImage: "camera.fill")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

struct HoverTrackingView: NSViewRepresentable {
    let onHoverChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onHoverChange: onHoverChange)
    }

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onHoverChange = context.coordinator.onHoverChange
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onHoverChange = context.coordinator.onHoverChange
    }

    final class Coordinator {
        let onHoverChange: (Bool) -> Void

        init(onHoverChange: @escaping (Bool) -> Void) {
            self.onHoverChange = onHoverChange
        }
    }

    final class TrackingView: NSView {
        var onHoverChange: ((Bool) -> Void)?
        private var trackingAreaRef: NSTrackingArea?
        private var isInside = false

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingAreaRef {
                removeTrackingArea(trackingAreaRef)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingAreaRef = area
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            guard !isInside else { return }
            isInside = true
            onHoverChange?(true)
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            guard isInside else { return }
            isInside = false
            onHoverChange?(false)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil, isInside {
                isInside = false
                onHoverChange?(false)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

struct MemoryCoverTile: View {
    let moment: MemoryMoment
    let selected: Bool
    let isHovering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            cover
            VStack(alignment: .leading, spacing: 4) {
                Text(moment.topic)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Image(systemName: moment.contentGroup.map { MemoryContentGroup.icon(for: $0) } ?? "tray")
                        .font(.caption)
                    Text(moment.contentGroup.map { MemoryContentGroup.label(for: $0) } ?? "Ungrouped")
                        .lineLimit(1)
                    Text(moment.galleryDate)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.10) : Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(selected ? Color.accentColor.opacity(0.8) : Color.black.opacity(0.06), lineWidth: selected ? 1.5 : 1)
        }
        .shadow(color: Color.black.opacity(0.05), radius: 8, y: 4)
        .animation(.easeOut(duration: 0.16), value: isHovering)
    }

    private var cover: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.08))
                    .offset(x: 8, y: 8)
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.12))
                    .offset(x: 4, y: 4)
                coverImage
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .clipped()
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 5) {
                            Image(systemName: isHovering ? "play.fill" : "livephoto")
                            Text("\(moment.liveFramePaths.count) frames")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.52), in: Capsule())
                        .padding(8)
                    }
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(9)
                }
            }
        }
        .aspectRatio(1.18, contentMode: .fit)
        .scaleEffect(isHovering ? 1.015 : 1)
    }

    @ViewBuilder
    private var coverImage: some View {
        if isHovering, let gif = moment.liveGIFPath {
            AnimatedGIFView(url: URL(fileURLWithPath: gif))
                .id("preview-\(moment.id)-playing")
        } else if let image = moment.coverImage {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .id("preview-\(moment.id)-static")
        } else {
            Image(systemName: "photo")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.06))
        }
    }
}

struct MemoryDetailPage: View {
    let moment: MemoryMoment
    let relatedMoments: [MemoryMoment]
    @Binding var prompt: String
    let sendPrompt: () -> Void
    let revealAction: () -> Void
    let backAction: () -> Void

    private let windowColumns = [
        GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 14),
    ]

    var body: some View {
        ZStack {
            Color(nsColor: .controlBackgroundColor)
                .ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    detailHero
                    detailSheet
                }
                .frame(maxWidth: 1160)
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var foregroundWindows: [MemoryWindowSnapshot] {
        moment.windowSnapshots.filter { WindowContextClassifier.isForeground($0, in: moment) }
    }

    private var backgroundWindows: [MemoryWindowSnapshot] {
        moment.windowSnapshots.filter { !WindowContextClassifier.isForeground($0, in: moment) }
    }

    private var detailHero: some View {
        ZStack(alignment: .topLeading) {
            detailPreview
                .frame(height: 360)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    LinearGradient(
                        colors: [Color.black.opacity(0.55), Color.clear, Color.black.opacity(0.42)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            HStack {
                Button(action: backAction) {
                    Label("Gallery", systemImage: "chevron.left")
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Button(action: revealAction) {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .help("Reveal files")
            }
            .padding(16)
            VStack(alignment: .leading, spacing: 8) {
                Spacer()
                Text(moment.topic)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .shadow(radius: 4)
                HStack(spacing: 12) {
                    Label(moment.primarySource, systemImage: "app.fill")
                    Label(moment.detailDate, systemImage: "calendar")
                    Label("\(moment.windowSnapshots.count) windows", systemImage: "macwindow")
                    Label("\(moment.liveFramePaths.count) frames", systemImage: "livephoto")
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
            }
            .padding(22)
        }
    }

    @ViewBuilder
    private var detailPreview: some View {
        if let image = moment.coverImage {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else if let gif = moment.liveGIFPath {
            AnimatedGIFView(url: URL(fileURLWithPath: gif))
        } else {
            Rectangle()
                .fill(Color.black.opacity(0.08))
                .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
        }
    }

    private var detailSheet: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
                Label("帮你总结", systemImage: "sparkles")
                    .font(.title2.bold())
                MarkdownSummaryView(markdown: moment.aiSummary ?? pendingSummary)
                    .textSelection(.enabled)
            }

            DetailMetricBar(moment: moment)

            DetailSection(
                title: "前台重点",
                subtitle: moment.frontmostApplication ?? "Unknown foreground app",
                systemImage: "scope"
            ) {
                if foregroundWindows.isEmpty {
                    ForegroundFallbackView(moment: moment)
                } else {
                    LazyVGrid(columns: windowColumns, alignment: .leading, spacing: 14) {
                        ForEach(foregroundWindows) { snapshot in
                            DetailWindowSnapshotCard(snapshot: snapshot, role: "Foreground")
                        }
                    }
                }
            }

            DetailSection(
                title: "后台补充信息",
                subtitle: "\(backgroundWindows.count) supporting windows",
                systemImage: "rectangle.stack"
            ) {
                if backgroundWindows.isEmpty {
                    Text("没有捕获到后台窗口。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    let groups = Dictionary(grouping: backgroundWindows) { WindowContextClassifier.category(for: $0) }
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(groups.keys.sorted(), id: \.self) { category in
                            BackgroundWindowGroup(
                                category: category,
                                snapshots: groups[category] ?? []
                            )
                        }
                    }
                }
            }

            if !relatedMoments.isEmpty {
                DetailSection(
                    title: "相关记忆",
                    subtitle: "Matched by app, tags, and window context",
                    systemImage: "link"
                ) {
                    VStack(spacing: 10) {
                        ForEach(relatedMoments) { related in
                            DetailRelatedMemoryRow(moment: related)
                        }
                    }
                }
            }

            DetailChatComposer(prompt: $prompt, sendPrompt: sendPrompt)
        }
        .padding(30)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.black.opacity(0.06), lineWidth: 1)
        }
        .padding(.top, 12)
    }

    private var pendingSummary: String {
        """
        ## 帮你总结
        这条记忆已经保存，正在等待 AI enrichment。前台截图会作为主线，后台窗口会作为补充证据分门别类整理。

        ## 前台重点
        \(moment.summary)

        ## 后台补充信息
        已捕获 \(moment.windowSnapshots.count) 个独立窗口截图，可用于还原当时打开的应用和上下文。
        """
    }
}

struct DetailSection<Content: View>: View {
    let title: String
    let subtitle: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: systemImage)
                    .font(.title3.bold())
                Spacer()
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            content
        }
    }
}

struct DetailMetricBar: View {
    let moment: MemoryMoment

    var body: some View {
        HStack(spacing: 10) {
            metric("Frontmost", value: moment.frontmostApplication ?? "Unknown", icon: "scope")
            metric("Group", value: moment.contentGroup.map { MemoryContentGroup.label(for: $0) } ?? "Ungrouped", icon: moment.contentGroup.map { MemoryContentGroup.icon(for: $0) } ?? "tray")
            metric("Windows", value: "\(moment.windowSnapshots.count)", icon: "macwindow")
            metric("Live", value: String(format: "%.1fs", moment.durationSeconds), icon: "livephoto")
            metric("Voice", value: moment.audioClipPath == nil ? "No clip" : "Attached", icon: "mic")
        }
    }

    private func metric(_ title: String, value: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct DetailWindowSnapshotCard: View {
    let snapshot: MemoryWindowSnapshot
    let role: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            preview
            HStack {
                Text(snapshot.appName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(role)
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(role == "Foreground" ? Color.accentColor.opacity(0.15) : Color.gray.opacity(0.14), in: Capsule())
            }
            Text(snapshot.title.isEmpty ? "Untitled window" : snapshot.title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let aiSummary = snapshot.aiSummary {
                MarkdownSummaryView(markdown: aiSummary, compact: true)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            } else {
                Label("AI summary pending", systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(role == "Foreground" ? Color.accentColor.opacity(0.06) : Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(role == "Foreground" ? Color.accentColor.opacity(0.22) : Color.black.opacity(0.08), lineWidth: 1)
        }
    }

    private var preview: some View {
        Group {
            if let image = NSImage(contentsOfFile: snapshot.imagePath) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 132)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .clipped()
        .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct ForegroundFallbackView: View {
    let moment: MemoryMoment

    var body: some View {
        HStack(spacing: 12) {
            if let image = moment.coverImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 180, height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .clipped()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("未匹配到独立前台窗口")
                    .font(.headline)
                Text("这通常是窗口标题或 bundle 名与前台应用名不完全一致。全屏截图仍然是判断用户主要意图的第一证据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct BackgroundWindowGroup: View {
    let category: String
    let snapshots: [MemoryWindowSnapshot]

    private let columns = [
        GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 14),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(category)
                    .font(.system(size: 15, weight: .semibold))
                Text("\(snapshots.count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(snapshots) { snapshot in
                    DetailWindowSnapshotCard(snapshot: snapshot, role: "Background")
                }
            }
        }
    }
}

struct DetailRelatedMemoryRow: View {
    let moment: MemoryMoment

    var body: some View {
        HStack(spacing: 12) {
            if let image = moment.coverImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 88, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .clipped()
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.black.opacity(0.08))
                    .frame(width: 88, height: 58)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(moment.topic)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(moment.previewSnippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct DetailChatComposer: View {
    @Binding var prompt: String
    let sendPrompt: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TextField("Ask about this memory", text: $prompt)
                .textFieldStyle(.roundedBorder)
                .onSubmit(sendPrompt)
            Button(action: sendPrompt) {
                Image(systemName: "paperplane.fill")
            }
            .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct MarkdownSummaryView: View {
    let markdown: String
    var compact = false

    private var blocks: [MarkdownBlock] {
        var parsed = MarkdownBlock.parse(markdown)
        if !compact,
           let first = parsed.first,
           first.kind == .heading,
           first.text == "帮你总结" {
            parsed.removeFirst()
        }
        return parsed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 12) {
            ForEach(blocks) { block in
                switch block.kind {
                case .heading:
                    Label(block.text, systemImage: icon(for: block.text))
                        .font(compact ? .caption.weight(.semibold) : .headline)
                        .padding(.top, compact ? 0 : 4)
                case .bullet:
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Color.secondary.opacity(0.55))
                            .frame(width: 4, height: 4)
                            .padding(.top, 7)
                        Text(tryAttributed(block.text))
                            .font(compact ? .caption : .callout)
                            .lineSpacing(3)
                    }
                case .paragraph:
                    Text(tryAttributed(block.text))
                        .font(compact ? .caption : .body)
                        .lineSpacing(4)
                }
            }
        }
    }

    private func tryAttributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }

    private func icon(for heading: String) -> String {
        if heading.contains("前台") { return "scope" }
        if heading.contains("后台") { return "rectangle.stack" }
        if heading.contains("追问") { return "questionmark.bubble" }
        if heading.contains("相关") { return "link" }
        return "sparkles"
    }
}

struct MarkdownBlock: Identifiable {
    enum Kind: Equatable {
        case heading
        case bullet
        case paragraph
    }

    let id = UUID()
    let kind: Kind
    let text: String

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        markdown
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .compactMap { line -> MarkdownBlock? in
                guard !line.isEmpty else { return nil }
                guard !isResponseMetadataLine(line) else { return nil }
                if line.hasPrefix("## ") {
                    return MarkdownBlock(kind: .heading, text: String(line.dropFirst(3)))
                }
                if line.hasPrefix("# ") {
                    return MarkdownBlock(kind: .heading, text: String(line.dropFirst(2)))
                }
                if line.hasPrefix("- ") {
                    return MarkdownBlock(kind: .bullet, text: String(line.dropFirst(2)))
                }
                if line.hasPrefix("* ") {
                    return MarkdownBlock(kind: .bullet, text: String(line.dropFirst(2)))
                }
                return MarkdownBlock(kind: .paragraph, text: line)
            }
    }

    private static func isResponseMetadataLine(_ line: String) -> Bool {
        let lowered = line.lowercased()
        if lowered == "assistant" || lowered == "message" || lowered == "completed" {
            return true
        }
        if lowered.hasPrefix("msg_") {
            return true
        }
        return false
    }
}

extension MemoryMoment {
    var primarySource: String {
        frontmostApplication?.nilIfEmpty ?? windowSnapshots.first?.appName ?? "Unknown app"
    }

    var coverImage: NSImage? {
        for path in displaySnapshotPaths + liveFramePaths {
            if let image = NSImage(contentsOfFile: path) {
                return image
            }
        }
        return nil
    }

    var galleryDate: String {
        Self.galleryFormatter.string(from: createdAt)
    }

    var detailDate: String {
        Self.detailFormatter.string(from: createdAt)
    }

    var previewSnippet: String {
        let blocks = MarkdownBlock.parse(aiSummary ?? summary)
            .filter { $0.kind != .heading }
            .map(\.text)
        return blocks.joined(separator: " ").nilIfEmpty ?? summary
    }

    private static let galleryFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter
    }()

    private static let detailFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()
}

struct MemoryDetailView: View {
    let moment: MemoryMoment?
    let relatedMoments: [MemoryMoment]
    let revealAction: () -> Void

    private let windowColumns = [
        GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 10),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Detail")
                            .font(.headline)
                        Text(moment?.id ?? "Select a memory")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(action: revealAction) {
                        Image(systemName: "folder")
                    }
                    .disabled(moment == nil)
                    .help("Reveal files")
                }

                if let moment {
                    let foregroundWindows = moment.windowSnapshots.filter { WindowContextClassifier.isForeground($0, in: moment) }
                    let backgroundWindows = moment.windowSnapshots.filter { !WindowContextClassifier.isForeground($0, in: moment) }
                    detailPreview(moment)
                    Text(moment.topic)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                    Text(moment.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    if let aiSummary = moment.aiSummary {
                        Text(.init(aiSummary))
                            .font(.callout)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    } else {
                        Text("AI memory summary pending. Selecting this memory will enrich the foreground task and all background windows when the API is reachable.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Label("\(moment.windowSnapshots.count) independent window screenshots", systemImage: "macwindow")
                        Label("\(moment.liveFramePaths.count) live frames", systemImage: "livephoto")
                        Label(moment.audioClipPath == nil ? "No voice clip" : "Voice clip attached", systemImage: "mic")
                        if let frontmost = moment.frontmostApplication {
                            Label(frontmost, systemImage: "app")
                        }
                    }
                    .foregroundStyle(.secondary)
                    .font(.caption)

                    Divider()
                    sectionHeader("Foreground Focus", subtitle: moment.frontmostApplication ?? "Unknown frontmost app")
                    if foregroundWindows.isEmpty {
                        Text("No frontmost application window matched the captured window list. The full display screenshot above remains the primary foreground evidence.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: windowColumns, alignment: .leading, spacing: 10) {
                            ForEach(foregroundWindows) { snapshot in
                                WindowSnapshotCard(
                                    snapshot: snapshot,
                                    role: "Foreground"
                                )
                            }
                        }
                    }

                    Divider()
                    sectionHeader("Background Context", subtitle: "Grouped as supporting evidence")
                    if backgroundWindows.isEmpty {
                        Text("No background windows were captured.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        let groups = Dictionary(grouping: backgroundWindows) { WindowContextClassifier.category(for: $0) }
                        ForEach(groups.keys.sorted(), id: \.self) { category in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(category)
                                    .font(.system(size: 13, weight: .semibold))
                                LazyVGrid(columns: windowColumns, alignment: .leading, spacing: 10) {
                                    ForEach(groups[category] ?? []) { snapshot in
                                        WindowSnapshotCard(snapshot: snapshot, role: "Background")
                                    }
                                }
                            }
                        }
                    }

                    if !relatedMoments.isEmpty {
                        Divider()
                        sectionHeader("Related Memories", subtitle: "Local matches by app, tags, and foreground context")
                        VStack(spacing: 8) {
                            ForEach(relatedMoments) { related in
                                RelatedMemoryRow(moment: related)
                            }
                        }
                    }
                } else {
                    Text("Capture or select a tile to inspect full screenshots, every independent app window, live frames, and voice clip metadata.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 60)
                }
            }
            .padding(14)
        }
    }

    private func sectionHeader(_ title: String, subtitle: String) -> some View {
        HStack(alignment: .lastTextBaseline) {
            Text(title)
                .font(.headline)
            Spacer()
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func detailPreview(_ moment: MemoryMoment) -> some View {
        if let path = moment.displaySnapshotPaths.first,
           let image = NSImage(contentsOfFile: path) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .clipped()
        } else if let gif = moment.liveGIFPath {
            AnimatedGIFView(url: URL(fileURLWithPath: gif))
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .clipped()
        } else {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.black.opacity(0.08))
                .frame(height: 150)
                .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
        }
    }
}

struct WindowSnapshotCard: View {
    let snapshot: MemoryWindowSnapshot
    let role: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            preview
            Text(snapshot.appName)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Text(snapshot.title.isEmpty ? "Untitled window" : snapshot.title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack {
                Text("\(Int(snapshot.frame.width))x\(Int(snapshot.frame.height))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(role)
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(role == "Foreground" ? Color.blue.opacity(0.15) : Color.gray.opacity(0.14), in: Capsule())
                Spacer()
                Image(systemName: snapshot.aiSummary == nil ? "sparkles" : "checkmark.circle.fill")
                    .foregroundColor(snapshot.aiSummary == nil ? Color(nsColor: .secondaryLabelColor) : Color(nsColor: .systemGreen))
            }
            if let aiSummary = snapshot.aiSummary {
                Text(aiSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            } else {
                Text("AI summary pending")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(8)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.black.opacity(0.08), lineWidth: 1)
        }
    }

    private var preview: some View {
        Group {
            if let image = NSImage(contentsOfFile: snapshot.imagePath) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 110)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .clipped()
        .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct RelatedMemoryRow: View {
    let moment: MemoryMoment

    var body: some View {
        HStack(spacing: 10) {
            if let path = moment.displaySnapshotPaths.first,
               let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 72, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .clipped()
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.black.opacity(0.08))
                    .frame(width: 72, height: 46)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(moment.topic)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(moment.aiSummary ?? moment.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(8)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct MemoryTile: View {
    let moment: MemoryMoment
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                preview
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.white, .blue)
                        .padding(10)
                }
            }
            Text(moment.topic)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
            HStack(spacing: 6) {
                Text(moment.createdAt, style: .relative)
                Text("-")
                Text("\(moment.liveFramePaths.count) frames")
                if moment.audioClipPath != nil {
                    Text("- voice")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(moment.tags.prefix(3), id: \.self) { tag in
                    Text(tag)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                }
            }
            if let aiSummary = moment.aiSummary {
                Text(aiSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(10)
        .background(selected ? Color.blue.opacity(0.12) : Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(selected ? Color.blue : Color.black.opacity(0.08), lineWidth: selected ? 2 : 1)
        }
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.black.opacity(0.10))
                .offset(x: 8, y: 8)
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.black.opacity(0.14))
                .offset(x: 4, y: 4)
            if let gif = moment.liveGIFPath {
                AnimatedGIFView(url: URL(fileURLWithPath: gif))
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            } else if let path = moment.displaySnapshotPaths.first,
                      let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
            }
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .clipped()
    }
}

struct AnimatedGIFView: NSViewRepresentable {
    let url: URL

    func makeNSView(context _: Context) -> NSImageView {
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.wantsLayer = true
        imageView.layer?.backgroundColor = NSColor.black.cgColor
        return imageView
    }

    func updateNSView(_ imageView: NSImageView, context _: Context) {
        imageView.image = NSImage(contentsOf: url)
        imageView.animates = true
    }

    static func dismantleNSView(_ imageView: NSImageView, coordinator _: ()) {
        imageView.animates = false
        imageView.image = nil
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var model = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings")
                .font(.title2.bold())
            Text("\(BuildInfo.displayName) - \(BuildInfo.bundleIdentifier)")
                .font(.caption)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text("OpenAI API Key")
                    .font(.headline)
                SecureField(state.apiKeyAvailable ? "Key saved in Keychain" : "sk-...", text: $apiKey)
                HStack {
                    TextField("Model", text: $model)
                    Button("Save") {
                        state.saveOpenAIKey(apiKey, model: model)
                        dismiss()
                    }
                    Button("Import env") {
                        state.importKeyFromEnvironment()
                    }
                }
                Text("The key is stored in macOS Keychain. Launching from Terminal can expose OPENAI_API_KEY for one-click import.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Permissions")
                    .font(.headline)
                HStack {
                    Button("Request Screen Recording") {
                        state.requestScreenPermission()
                    }
                    Button("Open Screen Recording") {
                        openPrivacyPane("Privacy_ScreenCapture")
                    }
                    Button("Open Accessibility Settings") {
                        openPrivacyPane("Privacy_Accessibility")
                    }
                    Button("Open Input Monitoring") {
                        openPrivacyPane("Privacy_ListenEvent")
                    }
                    Button("Open Microphone Settings") {
                        openPrivacyPane("Privacy_Microphone")
                    }
                }
            }
            if !state.statusNote.isEmpty {
                Text(state.statusNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(22)
        .onAppear {
            model = state.model
        }
    }

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private var window: NSWindow?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        state.boot()
        setupStatusItem()
        showMainWindow()
    }

    private func showMainWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let content = ContentView(state: state)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = BuildInfo.displayName
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "rectangle.stack.fill", accessibilityDescription: "Global Memory Assistant")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "\(BuildInfo.displayName) - click to open"
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(
            title: "Open Global Memory Assistant",
            action: #selector(openFromStatusItem),
            keyEquivalent: ""
        ))
        menu.addItem(NSMenuItem(
            title: "Capture 3 Seconds",
            action: #selector(captureFromStatusItem),
            keyEquivalent: ""
        ))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(
            title: "Quit",
            action: #selector(quitFromStatusItem),
            keyEquivalent: "q"
        ))
        for item in menu.items {
            item.target = self
        }
        item.menu = menu
        statusItem = item
    }

    @objc private func openFromStatusItem() {
        showMainWindow()
    }

    @objc private func captureFromStatusItem() {
        showMainWindow()
        state.captureNow()
    }

    @objc private func quitFromStatusItem() {
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private extension JSONEncoder {
    static var memory: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var memory: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private var appDelegate: AppDelegate?

MainActor.assumeIsolated {
    let app = NSApplication.shared
    appDelegate = AppDelegate()
    app.delegate = appDelegate
    app.run()
}
