import Foundation

enum ArgosError: LocalizedError {
    case pythonNotFound
    case workerScriptNotFound
    case notReady(String)
    case processExited
    case translationFailed(String)

    var errorDescription: String? {
        switch self {
        case .pythonNotFound:
            return "未找到本地离线翻译运行环境（Python 虚拟环境）。"
        case .workerScriptNotFound:
            return "未找到离线翻译脚本（argos_worker.py）。"
        case .notReady(let msg):
            return msg
        case .processExited:
            return "离线翻译引擎已退出，正在准备重试。"
        case .translationFailed(let msg):
            return "离线翻译失败：\(msg)"
        }
    }
}

actor ArgosTranslatorService {
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var readTask: Task<Void, Never>?
    private var isReady = false
    private var isStarting = false
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []
    private var pendingRequests: [String: CheckedContinuation<(text: String, latencyMs: Int), Error>] = [:]
    private var onStatusChange: (@Sendable (String) -> Void)?

    func setStatusHandler(_ handler: @escaping @Sendable (String) -> Void) {
        self.onStatusChange = handler
    }

    func ensureStarted(autoInstall: Bool = true) async throws {
        if isReady, let proc = process, proc.isRunning {
            return
        }
        if isStarting {
            try await withCheckedThrowingContinuation { cont in
                readyWaiters.append(cont)
            }
            return
        }

        isStarting = true
        isReady = false

        guard let pythonPath = locatePythonExecutable() else {
            isStarting = false
            let err = ArgosError.pythonNotFound
            failReadyWaiters(with: err)
            throw err
        }
        guard let workerPath = locateWorkerScript() else {
            isStarting = false
            let err = ArgosError.workerScriptNotFound
            failReadyWaiters(with: err)
            throw err
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        var args = ["-u", workerPath]
        if autoInstall {
            args.append("--auto-install")
        }
        proc.arguments = args

        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            isStarting = false
            failReadyWaiters(with: error)
            throw error
        }

        self.process = proc
        self.stdinHandle = inPipe.fileHandleForWriting

        onStatusChange?("正在加载 Argos 离线模型…")

        let outHandle = outPipe.fileHandleForReading
        readTask?.cancel()
        readTask = Task.detached { [weak self] in
            do {
                for try await line in outHandle.bytes.lines {
                    await self?.handleOutputLine(line)
                }
            } catch {
                // Pipe closed
            }
            await self?.handleProcessTerminated(errPipe: errPipe)
        }

        try await withCheckedThrowingContinuation { cont in
            if isReady {
                cont.resume()
            } else {
                readyWaiters.append(cont)
            }
        }
    }

    func translate(_ text: String) async throws -> (text: String, latencyMs: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", 0) }

        try await ensureStarted()

        guard let stdinHandle, let process, process.isRunning else {
            throw ArgosError.processExited
        }

        let reqID = UUID().uuidString
        let payload: [String: String] = ["id": reqID, "text": trimmed]
        let data = try JSONSerialization.data(withJSONObject: payload)
        var lineData = data
        lineData.append(0x0A) // newline

        return try await withCheckedThrowingContinuation { cont in
            pendingRequests[reqID] = cont
            do {
                try stdinHandle.write(contentsOf: lineData)
            } catch {
                pendingRequests.removeValue(forKey: reqID)
                cont.resume(throwing: error)
            }
        }
    }

    func stop() {
        readTask?.cancel()
        readTask = nil
        if let stdinHandle {
            if let quitData = "{\"cmd\":\"quit\"}\n".data(using: .utf8) {
                try? stdinHandle.write(contentsOf: quitData)
            }
            try? stdinHandle.close()
        }
        stdinHandle = nil
        if let process, process.isRunning {
            process.terminate()
        }
        process = nil
        isReady = false
        isStarting = false
        failAllPending(with: ArgosError.processExited)
    }

    // MARK: - Output Handling

    private func handleOutputLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if let event = json["event"] as? String {
            let msg = json["message"] as? String ?? ""
            switch event {
            case "status":
                onStatusChange?(msg)
            case "ready":
                isReady = true
                isStarting = false
                onStatusChange?("Argos 离线模型已就绪（OPUS-MT · 无需密钥）")
                let waiters = readyWaiters
                readyWaiters.removeAll()
                waiters.forEach { $0.resume() }
            case "error":
                isReady = false
                isStarting = false
                onStatusChange?("离线模型加载失败：\(msg)")
                failReadyWaiters(with: ArgosError.translationFailed(msg))
            default:
                break
            }
            return
        }

        if let reqID = json["id"] as? String, let cont = pendingRequests.removeValue(forKey: reqID) {
            if let errMsg = json["error"] as? String {
                cont.resume(throwing: ArgosError.translationFailed(errMsg))
            } else {
                let translated = json["translated"] as? String ?? ""
                let ms = json["ms"] as? Int ?? 0
                cont.resume(returning: (translated, ms))
            }
        }
    }

    private func handleProcessTerminated(errPipe: Pipe) {
        let stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrText = String(data: stderrData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        isReady = false
        isStarting = false
        process = nil
        stdinHandle = nil

        let err: Error = stderrText.isEmpty
            ? ArgosError.processExited
            : ArgosError.translationFailed(String(stderrText.prefix(240)))
        failReadyWaiters(with: err)
        failAllPending(with: err)
    }

    private func failReadyWaiters(with error: Error) {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        waiters.forEach { $0.resume(throwing: error) }
    }

    private func failAllPending(with error: Error) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        pending.values.forEach { $0.resume(throwing: error) }
    }

    // MARK: - Resource Discovery

    private func locatePythonExecutable() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent(".venv/bin/python3").path)
            // If app is inside project/dist/App.app, check ../../.venv
            let parent2 = resURL
                .deletingLastPathComponent() // Contents
                .deletingLastPathComponent() // .app
                .deletingLastPathComponent() // dist or project
            candidates.append(parent2.appendingPathComponent(".venv/bin/python3").path)
            candidates.append(parent2.deletingLastPathComponent().appendingPathComponent(".venv/bin/python3").path)
        }

        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        candidates.append(execDir.appendingPathComponent(".venv/bin/python3").path)
        candidates.append(execDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".venv/bin/python3").path)

        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("YouTubeLiveTranslate/.venv/bin/python3").path
        if let appSupport { candidates.append(appSupport) }

        let cwd = fm.currentDirectoryPath
        candidates.append(URL(fileURLWithPath: cwd).appendingPathComponent(".venv/bin/python3").path)

        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    private func locateWorkerScript() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("argos_worker.py").path)
            let parent2 = resURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            candidates.append(parent2.appendingPathComponent("Resources/argos_worker.py").path)
            candidates.append(parent2.deletingLastPathComponent().appendingPathComponent("Resources/argos_worker.py").path)
        }

        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        candidates.append(execDir.appendingPathComponent("Resources/argos_worker.py").path)
        candidates.append(execDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/argos_worker.py").path)
        let cwd = fm.currentDirectoryPath
        candidates.append(URL(fileURLWithPath: cwd).appendingPathComponent("Resources/argos_worker.py").path)

        return candidates.first { fm.fileExists(atPath: $0) }
    }
}
