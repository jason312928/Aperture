import Foundation
import Observation

@MainActor @Observable
final class LiveReply {
    @ObservationIgnored private(set) var content = ""
    private(set) var reasoning = ""
    private(set) var contextTextBytes = 0
    private(set) var hasContent = false
    private(set) var hasReasoning = false
    let id = newID()
    private(set) var sources: [WebSource] = []
    private(set) var searching = false
    private(set) var reconnecting = false
    @ObservationIgnored private(set) var telemetry: ResponseTelemetry?
    @ObservationIgnored private(set) var firstToken: ContinuousClock.Instant?
    var partialText: String { content + pendingText }
    let model: String
    let targetMessageID: String?
    private let startedAt: ContinuousClock.Instant
    private(set) var finishedElapsed: Double?
    var elapsed: Double { finishedElapsed ?? startedAt.duration(to: .now).secondsValue }
    @ObservationIgnored private(set) var usage: TokenUsage?

    @ObservationIgnored private var visible = true
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingReasoning = ""
    @ObservationIgnored private var pendingSources: [WebSource]?
    @ObservationIgnored private var pendingSearching = false
    @ObservationIgnored private var pendingReconnecting = false
    @ObservationIgnored private var textObservers: [UUID: AsyncStream<String>.Continuation] = [:]
    @ObservationIgnored private var nextFrame = ContinuousClock.now
    @ObservationIgnored private var frameTask: Task<Void, Never>?

    init(model: String, target: Message? = nil, continuing: Bool = false,
         startedAt: ContinuousClock.Instant = .now) {
        self.model = model
        self.startedAt = startedAt
        targetMessageID = target?.id
        if continuing, let target {
            content = target.content
            reasoning = target.reasoning ?? ""
            sources = target.sources ?? []
            hasContent = !content.isEmpty
            hasReasoning = !reasoning.isEmpty
        }
    }

    func textUpdates() -> AsyncStream<String> {
        let id = UUID()
        let (stream, observer) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        textObservers[id] = observer
        observer.yield(content)
        observer.onTermination = { [weak self] _ in
            Task { @MainActor in self?.textObservers.removeValue(forKey: id) }
        }
        return stream
    }

    func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        frameTask?.cancel()
        frameTask = nil
        if visible {
            publishStatus()
            publishFrame()
        }
    }

    var receivedSources: [WebSource] { pendingSources ?? sources }

    func setReconnecting(_ reconnecting: Bool) {
        pendingReconnecting = reconnecting
        if visible { publishStatus() }
    }

    func append(_ event: AIWorker.Event) {
        if let usage = event.usage { self.usage = usage }
        if let telemetry = event.telemetry { self.telemetry = telemetry }
        if event.type == .searching { pendingSearching = true }
        if let sources = event.sources {
            pendingSources = sources
            pendingSearching = false
        }
        if visible, event.type == .searching || event.sources != nil { publishStatus() }
        guard let value = event.value, !value.isEmpty else { return }
        switch event.type {
        case .text:
            if firstToken == nil, !value.trimmed.isEmpty { firstToken = .now }
            pendingText += value
        case .reasoning: pendingReasoning += value
        default: return
        }
        guard visible, frameTask == nil else { return }
        let deadline = nextFrame
        if ContinuousClock.now >= deadline {
            publishFrame()
        } else {
            frameTask = Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                self.frameTask = nil
                self.publishFrame()
            }
        }
    }

    func finish(status: Message.Status, error: String?) -> Message {
        finishedElapsed = elapsed
        frameTask?.cancel()
        frameTask = nil
        for observer in textObservers.values { observer.finish() }
        textObservers.removeAll()
        let thought = reasoning + pendingReasoning
        return Message(id: id, role: .assistant, content: content + pendingText,
                       reasoning: thought.isEmpty ? nil : thought, model: model, status: status, error: error,
                       sources: receivedSources.isEmpty ? nil : receivedSources, replyElapsed: finishedElapsed)
    }

    private func publishStatus() {
        if let pendingSources {
            sources = pendingSources
            self.pendingSources = nil
        }
        if searching != pendingSearching { searching = pendingSearching }
        if reconnecting != pendingReconnecting { reconnecting = pendingReconnecting }
    }

    private func publishFrame() {
        guard !pendingText.isEmpty || !pendingReasoning.isEmpty else { return }
        nextFrame = .now + .milliseconds(16)
        if !pendingText.isEmpty {
            content += pendingText
            contextTextBytes += pendingText.utf8.count
            pendingText = ""
            if !hasContent { hasContent = true }
            for observer in textObservers.values { observer.yield(content) }
        }
        if !pendingReasoning.isEmpty {
            reasoning += pendingReasoning
            pendingReasoning = ""
            if !hasReasoning { hasReasoning = true }
        }
    }
}
