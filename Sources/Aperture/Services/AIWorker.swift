import Foundation

struct AIConnection: Encodable, Sendable {
    let kind: ProviderKind
    let baseURL: String
    let apiKey: String
}

struct AIMessage: Encodable, Sendable {
    struct Part: Encodable, Sendable {
        let type: String
        var text: String?
        var data: Data?
        var mediaType: String?
        var filename: String?
    }

    let role: Message.Role
    var content: String?
    var parts: [Part]?
}

actor AIWorker {
    enum Operation: String, Encodable { case chat, models, verify, cancel }

    struct Event: Decodable, Sendable {
        enum Kind: String, Decodable { case text, reasoning, usage, done, error }
        let id: String
        let type: Kind
        let value: String?
        let models: [CatalogModel]?
        let usage: TokenUsage?
    }

    private struct Request: Encodable {
        let id: String
        let operation: Operation
        var profile: AIConnection?
        var model: String?
        var messages: [AIMessage]?
        var language: String?
    }

    private typealias Reply = AsyncThrowingStream<Event, Error>
    private struct Worker {
        let id: UUID
        let process: Process
        let input: FileHandle
        let output: FileHandle
    }

    private var worker: Worker?
    private var requests: [String: Reply.Continuation] = [:]
    private var pending = Data()

    func stream(_ operation: Operation, profile: AIConnection, model: String? = nil, messages: [AIMessage]? = nil)
        throws -> AsyncThrowingStream<Event, Error> {
        try Task.checkCancellation()
        let id = newID()
        let (stream, continuation) = Reply.makeStream()
        try startIfNeeded()
        requests[id] = continuation
        continuation.onTermination = { [weak self] result in
            if case .cancelled = result { Task { await self?.cancel(id) } }
        }
        do {
            try write(Request(id: id, operation: operation, profile: profile, model: model, messages: messages,
                              language: AppLanguage.current.rawValue))
        } catch {
            if let worker { disconnected(worker.id) }
            throw ApertureError("AI Core 连接已断开，可以重试。", "AI Core disconnected. You can try again.", "AI Core との接続が切れました。もう一度お試しください。")
        }
        return stream
    }

    func models(_ connection: AIConnection) async throws -> [CatalogModel] {
        for try await event in try stream(.models, profile: connection) {
            if let models = event.models { return models }
        }
        try Task.checkCancellation()
        return []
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
        worker = Worker(id: id, process: process, input: stdin.fileHandleForWriting, output: source)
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

    private func write(_ request: Request) throws {
        guard let worker else { throw ApertureError("AI Core 未启动。", "AI Core did not start.", "AI Core が起動していません。") }
        var line = try JSONEncoder().encode(request)
        line.append(10)
        try worker.input.write(contentsOf: line)
    }

    private func cancel(_ id: String) {
        guard let continuation = requests.removeValue(forKey: id) else { return }
        continuation.finish(throwing: CancellationError())
        try? write(Request(id: id, operation: .cancel))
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
            case .text, .reasoning, .usage:
                continuation.yield(event)
            case .done:
                requests.removeValue(forKey: event.id)
                continuation.yield(event)
                continuation.finish()
            case .error:
                requests.removeValue(forKey: event.id)
                continuation.finish(throwing: event.value.map(ApertureError.init) ??
                    ApertureError("请求失败，请检查 API 设置。", "The request failed. Check API Connections.", "リクエストに失敗しました。API 接続の設定を確認してください。"))
            }
        }
        if start != pending.startIndex { pending.removeSubrange(..<start) }
    }

    private func disconnected(_ id: UUID) {
        guard let worker, worker.id == id else { return }
        worker.output.readabilityHandler = nil
        try? worker.input.close()
        if worker.process.isRunning { worker.process.terminate() }
        self.worker = nil
        pending.removeAll()
        for continuation in requests.values {
            continuation.finish(throwing: ApertureError("AI Core 连接已断开，可以重试。", "AI Core disconnected. You can try again.",
                "AI Core との接続が切れました。もう一度お試しください。"))
        }
        requests.removeAll()
    }
}
