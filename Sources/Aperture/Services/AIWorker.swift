import Foundation

struct AIConnection: Encodable, Sendable {
    let kind: ProviderKind
    let baseURL: String
    let apiKey: String
    var reasoningHints: ReasoningHints? = nil
}

struct AIMessage: Encodable, Sendable {
    struct Part: Encodable, Sendable {
        let type: String
        var text: String?
        var data: Data?
        var mediaType: String?
        var filename: String?
        var byteLength: Int?
    }

    let role: Message.Role
    var content: String?
    var parts: [Part]?
}

actor AIWorker {
    enum Operation: String, Encodable { case chat, models, modelSettings, verify, countTokens, cancel }

    struct Event: Decodable, Sendable {
        enum Kind: String, Decodable { case text, file, reasoning, usage, searching, sources, telemetry, done, error }
        let id: String
        let type: Kind
        let value: String?
        let models: [CatalogModel]?
        let usage: TokenUsage?
        var modelSettings: ModelSettings? = nil
        var sources: [WebSource]? = nil
        var telemetry: ResponseTelemetry? = nil
        var count: Int? = nil
        var retryable: Bool? = nil
        var contextLimit: Bool? = nil
        var pdfRejected: Bool? = nil
    }

    struct Failure: LocalizedError {
        let detail: String
        var retryable = false
        var contextLimit = false
        var pdfRejected = false
        var errorDescription: String? { detail }
    }

    private struct Request: Encodable, Sendable {
        let id: String
        let operation: Operation
        var profile: AIConnection?
        var model: String?
        var messages: [AIMessage]?
        var language: String?
        var reasoning: ReasoningSelection?
        var options: ChatRequestOptions?
    }

    private typealias Reply = AsyncThrowingStream<Event, Error>
    private struct Worker {
        let id: UUID
        let process: Process
        let input: InputWriter
        let output: FileHandle
    }

    private final class InputWriter: @unchecked Sendable {
        private let queue = DispatchQueue(label: "Aperture.AIWorker.input", qos: .userInitiated)
        private let pipe: FileHandle

        init(_ pipe: FileHandle) {
            self.pipe = pipe
            _ = fcntl(pipe.fileDescriptor, F_SETNOSIGPIPE, 1)
        }

        func write(_ request: Request, onFailure: @escaping @Sendable () -> Void) {
            queue.async { [pipe] in
                var header = request
                var attachments: [Data] = []
                if let messages = request.messages {
                    header.messages = messages.map { message in
                        var message = message
                        message.parts = message.parts?.map { part in
                            guard let data = part.data else { return part }
                            attachments.append(data)
                            var part = part
                            part.byteLength = data.count
                            part.data = nil
                            return part
                        }
                        return message
                    }
                }
                do {
                    var line = try JSONEncoder().encode(header)
                    line.append(10)
                    // Keep the header and its byte ranges contiguous on the pipe.
                    try pipe.write(contentsOf: line)
                    for data in attachments { try pipe.write(contentsOf: data) }
                } catch { onFailure() }
            }
        }

        func close() { queue.async { [pipe] in try? pipe.close() } }
    }

    private var worker: Worker?
    private var requests: [String: Reply.Continuation] = [:]
    private var pending = Data()

    func stream(_ operation: Operation, profile: AIConnection, model: String? = nil, messages: [AIMessage]? = nil,
                reasoning: ReasoningSelection? = nil, options: ChatRequestOptions? = nil)
        throws -> AsyncThrowingStream<Event, Error> {
        try Task.checkCancellation()
        let id = newID()
        let (stream, continuation) = Reply.makeStream()
        try startIfNeeded()
        requests[id] = continuation
        continuation.onTermination = { [weak self] result in
            if case .cancelled = result { Task { await self?.cancel(id) } }
        }
        write(Request(id: id, operation: operation, profile: profile, model: model, messages: messages,
                      language: AppLanguage.current.rawValue, reasoning: reasoning, options: options))
        return stream
    }

    func models(_ connection: AIConnection) async throws -> [CatalogModel] {
        for try await event in try stream(.models, profile: connection) {
            if let models = event.models { return models }
        }
        try Task.checkCancellation()
        return []
    }

    func modelSettings(_ key: ModelSettingsKey) async throws -> ModelSettings? {
        let connection = AIConnection(kind: key.kind, baseURL: key.baseURL, apiKey: "", reasoningHints: key.reasoningHints)
        for try await event in try stream(.modelSettings, profile: connection, model: key.selection.model) {
            if let settings = event.modelSettings { return settings }
        }
        return nil
    }

    func count(_ connection: AIConnection, model: String, messages: [AIMessage], generation: GenerationOptions?) async throws -> Int? {
        for try await event in try stream(.countTokens, profile: connection, model: model, messages: messages,
                                            options: ChatRequestOptions(generation: generation)) {
            if let count = event.count { return count }
        }
        try Task.checkCancellation()
        return nil
    }

    func verify(_ connection: AIConnection, model: String) async throws {
        for try await _ in try stream(.verify, profile: connection, model: model) {}
        try Task.checkCancellation()
    }

    private func startIfNeeded() throws {
        if worker != nil { return }
        guard let resources = Bundle.main.resourceURL else { throw ApertureError("找不到 AI Core。", "Could not find AI Core.", "AI Core が見つかりません。") }
        let executable = resources.appendingPathComponent("AI/node")
        let script = resources.appendingPathComponent("AI/server/worker.mjs")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ApertureError("缺少 AI Core 运行环境，请重新构建 Aperture。", "The AI Core runtime is missing. Rebuild Aperture.",
                "AI Core の実行環境がありません。Aperture を再ビルドしてください。")
        }

        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = executable
        process.arguments = [script.path]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // JSON lines on stdout are reserved for the private protocol.
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "NODE_OPTIONS")
        environment.removeValue(forKey: "NODE_PATH")
        process.environment = environment
        try process.run()

        let id = UUID()
        let source = stdout.fileHandleForReading
        worker = Worker(id: id, process: process, input: InputWriter(stdin.fileHandleForWriting), output: source)
        let (chunks, receiver) = AsyncStream<Data>.makeStream()
        source.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                receiver.finish()
            } else {
                receiver.yield(data)
            }
        }
        Task { [weak self] in
            for await chunk in chunks { await self?.receive(chunk, workerID: id) }
            await self?.disconnected(id)
        }
    }

    private func write(_ request: Request) {
        guard let worker else { return }
        let id = worker.id
        worker.input.write(request) { [weak self] in
            Task { await self?.disconnected(id) }
        }
    }

    private func cancel(_ id: String) {
        guard let continuation = requests.removeValue(forKey: id) else { return }
        continuation.finish(throwing: CancellationError())
        write(Request(id: id, operation: .cancel))
    }

    private func receive(_ data: Data, workerID: UUID) {
        guard worker?.id == workerID else { return }
        pending.append(data)
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 10) {
            defer { start = pending.index(after: newline) }
            guard let event = try? JSONDecoder().decode(Event.self, from: pending[start..<newline]),
                  let continuation = requests[event.id] else { continue }
            switch event.type {
            case .text, .file, .reasoning, .usage, .searching, .sources, .telemetry:
                continuation.yield(event)
            case .done:
                requests.removeValue(forKey: event.id)
                continuation.yield(event)
                continuation.finish()
            case .error:
                requests.removeValue(forKey: event.id)
                let detail = event.value ?? AppLanguage.current.text("请求失败，请检查 API 设置。",
                    "The request failed. Check API Connections.", "リクエストに失敗しました。API 接続を確認してください。")
                continuation.finish(throwing: Failure(detail: detail, retryable: event.retryable == true,
                                                      contextLimit: event.contextLimit == true, pdfRejected: event.pdfRejected == true))
            }
        }
        if start != pending.startIndex { pending.removeSubrange(..<start) }
    }

    func shutdown() {
        if let worker { disconnected(worker.id) }
    }

    private func disconnected(_ id: UUID) {
        guard let worker, worker.id == id else { return }
        worker.output.readabilityHandler = nil
        if worker.process.isRunning { worker.process.terminate() }
        worker.input.close()
        self.worker = nil
        pending.removeAll()
        for continuation in requests.values {
            continuation.finish(throwing: Failure(detail: AppLanguage.current.text("AI Core 连接已断开，可以重试。",
                "AI Core disconnected. You can try again.", "AI Core との接続が切れました。もう一度お試しください。"), retryable: true))
        }
        requests.removeAll()
    }
}
