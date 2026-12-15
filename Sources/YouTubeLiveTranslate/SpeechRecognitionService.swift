import AVFoundation
import Foundation

enum SpeechServiceError: LocalizedError {
    case pythonNotFound
    case workerScriptNotFound
    case startupFailed(String)

    var errorDescription: String? {
        switch self {
        case .pythonNotFound:
            return "未找到本地离线语音运行环境。"
        case .workerScriptNotFound:
            return "未找到本地离线语音识别脚本（whisper_worker.py）。"
        case .startupFailed(let msg):
            return "本地离线语音识别启动失败：\(msg)"
        }
    }
}

final class SpeechRecognitionService {
    var onLivePartialText: ((String) -> Void)?
    var onCommittedSentence: ((String) -> Void)?
    var onStatusChange: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let audioQueue = DispatchQueue(label: "com.youtubelivetranslate.speech-audio", qos: .userInteractive)
    private let stateQueue = DispatchQueue(label: "com.youtubelivetranslate.speech-state")

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var readTask: Task<Void, Never>?
    private var isWorkerReady = false
    private var isStarting = false
    private var isAcceptingAudio = false
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []

    private var audioConverter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private let targetFormat: AVAudioFormat

    init() {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        )!
    }

    var isOnDeviceSupported: Bool { true }

    func warmUp() async {
        do {
            try await ensureWorkerStarted()
        } catch {
            onStatusChange?("本地语音模型未就绪：\(error.localizedDescription)")
        }
    }

    func start() async throws {
        try await ensureWorkerStarted()
        // Synchronously reset audio converter & worker state before accepting fresh audio
        audioQueue.sync {
            self.audioConverter = nil
            self.converterInputFormat = nil
            let handle: FileHandle? = self.stateQueue.sync {
                (self.isWorkerReady && self.process?.isRunning == true) ? self.stdinHandle : nil
            }
            if let handle {
                let resetChunk = Self.makeResetChunkData()
                try? handle.write(contentsOf: resetChunk)
            }
        }
        stateQueue.sync {
            isAcceptingAudio = true
        }
        onStatusChange?("本地离线英文识别运行中")
    }

    func stop() {
        stateQueue.sync {
            isAcceptingAudio = false
        }
        // Reset worker buffers immediately so stale audio never leaks into the next resume
        audioQueue.async { [weak self] in
            guard let self else { return }
            let handle: FileHandle? = self.stateQueue.sync {
                (self.isWorkerReady && self.process?.isRunning == true) ? self.stdinHandle : nil
            }
            if let handle {
                let resetChunk = Self.makeResetChunkData()
                try? handle.write(contentsOf: resetChunk)
            }
            self.audioConverter = nil
            self.converterInputFormat = nil
        }
        onLivePartialText?("")
    }

    /// 1600 NaN floats (100ms chunk) tells whisper_worker.py to immediately reset its buffers & VAD state.
    private static func makeResetChunkData() -> Data {
        var samples = [Float](repeating: .nan, count: 1600)
        return samples.withUnsafeMutableBufferPointer { ptr in
            Data(buffer: ptr)
        }
    }

    func shutdown() {
        stateQueue.sync {
            isAcceptingAudio = false
            isWorkerReady = false
            isStarting = false
            readTask?.cancel()
            readTask = nil
            try? stdinHandle?.close()
            stdinHandle = nil
            if let proc = process, proc.isRunning {
                proc.terminate()
            }
            process = nil
            let waiters = readyWaiters
            readyWaiters.removeAll()
            waiters.forEach { $0.resume(throwing: SpeechServiceError.startupFailed("已关闭")) }
        }
    }

    func appendAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let handle: FileHandle? = self.stateQueue.sync {
                (self.isAcceptingAudio && self.isWorkerReady && self.process?.isRunning == true) ? self.stdinHandle : nil
            }
            guard let handle else { return }
            guard let mono16k = self.convertToTargetFormat(buffer),
                  let floatData = mono16k.floatChannelData else {
                return
            }
            let frameCount = Int(mono16k.frameLength)
            guard frameCount > 0 else { return }

            let byteCount = frameCount * MemoryLayout<Float>.size
            let data = Data(bytes: floatData[0], count: byteCount)
            do {
                try handle.write(contentsOf: data)
            } catch {
                // Worker pipe closed; will auto-restart on next start
            }
        }
    }

    // MARK: - Worker Lifecycle

    private func ensureWorkerStarted() async throws {
        enum StartAction {
            case alreadyReady
            case waitForInFlight
            case launchNew
        }

        let action: StartAction = stateQueue.sync {
            if isWorkerReady, let proc = process, proc.isRunning {
                return .alreadyReady
            }
            if isStarting {
                return .waitForInFlight
            }
            isStarting = true
            isWorkerReady = false
            return .launchNew
        }

        switch action {
        case .alreadyReady:
            return
        case .waitForInFlight:
            try await withCheckedThrowingContinuation { cont in
                stateQueue.sync {
                    if isWorkerReady {
                        cont.resume()
                    } else {
                        readyWaiters.append(cont)
                    }
                }
            }
            return
        case .launchNew:
            break
        }

        guard let pythonPath = locatePythonExecutable() else {
            finishStart(with: .failure(SpeechServiceError.pythonNotFound))
            throw SpeechServiceError.pythonNotFound
        }
        guard let workerPath = locateWorkerScript() else {
            finishStart(with: .failure(SpeechServiceError.workerScriptNotFound))
            throw SpeechServiceError.workerScriptNotFound
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-u", workerPath]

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
            finishStart(with: .failure(error))
            throw error
        }

        stateQueue.sync {
            self.process = proc
            self.stdinHandle = inPipe.fileHandleForWriting
        }

        onStatusChange?("正在加载本地离线英文语音模型…")

        let outHandle = outPipe.fileHandleForReading
        let task = Task.detached { [weak self] in
            do {
                for try await line in outHandle.bytes.lines {
                    self?.handleOutputLine(line)
                }
            } catch {
                // Pipe closed
            }
            self?.handleProcessTerminated(errPipe: errPipe)
        }
        stateQueue.sync {
            self.readTask?.cancel()
            self.readTask = task
        }

        try await withCheckedThrowingContinuation { cont in
            stateQueue.sync {
                if isWorkerReady {
                    cont.resume()
                } else {
                    readyWaiters.append(cont)
                }
            }
        }
    }

    private func handleOutputLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = json["event"] as? String else {
            return
        }

        switch event {
        case "status":
            if let msg = json["message"] as? String {
                onStatusChange?(msg)
            }
        case "ready":
            let msg = (json["message"] as? String) ?? "本地离线英文识别已就绪"
            onStatusChange?(msg)
            finishStart(with: .success(()))
        case "partial":
            let text = (json["text"] as? String) ?? ""
            onLivePartialText?(text)
        case "final":
            let text = (json["text"] as? String) ?? ""
            if !text.isEmpty {
                onCommittedSentence?(text)
            }
        case "error":
            let msg = (json["message"] as? String) ?? "语音识别异常"
            onStatusChange?(msg)
            onError?(msg)
            finishStart(with: .failure(SpeechServiceError.startupFailed(msg)))
        default:
            break
        }
    }

    private func handleProcessTerminated(errPipe: Pipe) {
        let stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrText = String(data: stderrData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let err = SpeechServiceError.startupFailed(stderrText.isEmpty ? "本地语音识别进程已退出" : String(stderrText.prefix(240)))
        stateQueue.sync {
            isWorkerReady = false
            isStarting = false
            process = nil
            stdinHandle = nil
            let waiters = readyWaiters
            readyWaiters.removeAll()
            waiters.forEach { $0.resume(throwing: err) }
        }
    }

    private func finishStart(with result: Result<Void, Error>) {
        stateQueue.sync {
            isStarting = false
            switch result {
            case .success:
                isWorkerReady = true
            case .failure:
                isWorkerReady = false
            }
            let waiters = readyWaiters
            readyWaiters.removeAll()
            for cont in waiters {
                switch result {
                case .success:
                    cont.resume()
                case .failure(let err):
                    cont.resume(throwing: err)
                }
            }
        }
    }

    // MARK: - Audio Conversion (Any Format -> 16kHz Mono Float32)

    private func convertToTargetFormat(_ inputBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let inputFormat = inputBuffer.format
        if inputFormat.sampleRate == targetFormat.sampleRate &&
            inputFormat.channelCount == targetFormat.channelCount &&
            inputFormat.commonFormat == targetFormat.commonFormat &&
            !inputFormat.isInterleaved {
            return inputBuffer
        }

        if audioConverter == nil || converterInputFormat != inputFormat {
            audioConverter = AVAudioConverter(from: inputFormat, to: targetFormat)
            converterInputFormat = inputFormat
        }
        guard let converter = audioConverter else { return nil }

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outCapacity = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }

        var hasProvidedInput = false
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if hasProvidedInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            hasProvidedInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        if status == .error || error != nil || outputBuffer.frameLength == 0 {
            return nil
        }
        return outputBuffer
    }

    // MARK: - Resource Discovery

    private func locatePythonExecutable() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent(".venv/bin/python3").path)
            let parent2 = resURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            candidates.append(parent2.appendingPathComponent(".venv/bin/python3").path)
            candidates.append(parent2.deletingLastPathComponent().appendingPathComponent(".venv/bin/python3").path)
        }

        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        candidates.append(execDir.appendingPathComponent(".venv/bin/python3").path)
        candidates.append(execDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".venv/bin/python3").path)
        let cwd = fm.currentDirectoryPath
        candidates.append(URL(fileURLWithPath: cwd).appendingPathComponent(".venv/bin/python3").path)

        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    private func locateWorkerScript() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("whisper_worker.py").path)
            let parent2 = resURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            candidates.append(parent2.appendingPathComponent("Resources/whisper_worker.py").path)
            candidates.append(parent2.deletingLastPathComponent().appendingPathComponent("Resources/whisper_worker.py").path)
        }

        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        candidates.append(execDir.appendingPathComponent("Resources/whisper_worker.py").path)
        candidates.append(execDir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/whisper_worker.py").path)
        let cwd = fm.currentDirectoryPath
        candidates.append(URL(fileURLWithPath: cwd).appendingPathComponent("Resources/whisper_worker.py").path)

        return candidates.first { fm.fileExists(atPath: $0) }
    }
}
