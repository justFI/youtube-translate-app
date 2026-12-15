import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

enum AudioCaptureError: LocalizedError {
    case noDisplayFound
    case appNotFound(String)
    case screenPermissionDenied
    case microphonePermissionDenied
    case audioEngineFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDisplayFound:
            return "未检测到可用屏幕，无法开启系统声音监听。"
        case .appNotFound(let name):
            return "未找到正在运行的「\(name)」，请先打开该软件或改选“全部系统声音”。"
        case .screenPermissionDenied:
            return "需要先在系统设置中开启“屏幕与系统音频录制”权限，才能监听 YouTube 声音。"
        case .microphonePermissionDenied:
            return "需要先在系统设置中开启“麦克风”权限。"
        case .audioEngineFailed(let msg):
            return "音频采集启动失败：\(msg)"
        }
    }
}

final class AudioCaptureService: NSObject, SCStreamOutput, SCStreamDelegate {
    var onAudioBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onAudioLevel: ((Float) -> Void)?
    var onError: ((String) -> Void)?

    private var stream: SCStream?
    private var audioEngine: AVAudioEngine?
    private let sampleQueue = DispatchQueue(label: "com.youtubelivetranslate.audio-capture", qos: .userInteractive)
    private var lastLevelReportTime: CFAbsoluteTime = 0

    static let browserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "company.thebrowser.Browser", // Arc
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.brave.Browser",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi"
    ]

    func fetchRunningApps() async -> [RunningAudioApp] {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let myBundleID = Bundle.main.bundleIdentifier
            var seen = Set<String>()
            var apps: [RunningAudioApp] = []
            for app in content.applications {
                let bid = app.bundleIdentifier
                guard !bid.isEmpty, bid != myBundleID, !seen.contains(bid) else { continue }
                let name = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                seen.insert(bid)
                apps.append(
                    RunningAudioApp(
                        id: bid,
                        name: name,
                        isLikelyBrowser: Self.browserBundleIDs.contains(bid)
                    )
                )
            }
            return apps.sorted { lhs, rhs in
                if lhs.isLikelyBrowser != rhs.isLikelyBrowser {
                    return lhs.isLikelyBrowser && !rhs.isLikelyBrowser
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        } catch {
            return []
        }
    }

    func start(source: AudioSourceSelection) async throws {
        await stop()
        switch source {
        case .microphone:
            try await startMicrophoneCapture()
        case .systemAudio:
            try await startSystemAudioCapture(targetBundleID: nil, targetAppName: nil)
        case .app(let bundleID, let name):
            try await startSystemAudioCapture(targetBundleID: bundleID, targetAppName: name)
        }
    }

    func stop() async {
        if let activeStream = stream {
            stream = nil
            try? await activeStream.stopCapture()
        }
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
        onAudioLevel?(0)
    }

    private func startSystemAudioCapture(targetBundleID: String?, targetAppName: String?) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw AudioCaptureError.screenPermissionDenied
        }

        guard let display = content.displays.first else {
            throw AudioCaptureError.noDisplayFound
        }

        let filter: SCContentFilter
        if let bundleID = targetBundleID {
            guard let targetApp = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
                throw AudioCaptureError.appNotFound(targetAppName ?? bundleID)
            }
            filter = SCContentFilter(display: display, including: [targetApp], exceptingWindows: [])
        } else {
            let myBundleID = Bundle.main.bundleIdentifier
            let excluded = content.applications.filter { $0.bundleIdentifier == myBundleID }
            filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        // Minimal video footprint since ScreenCaptureKit requires a display filter.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        try await newStream.startCapture()
        self.stream = newStream
    }

    private func startMicrophoneCapture() async throws {
        let granted: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            granted = true
        case .notDetermined:
            granted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            granted = false
        }
        guard granted else {
            throw AudioCaptureError.microphonePermissionDenied
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.reportLevel(from: buffer)
            self.onAudioBuffer?(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
            self.audioEngine = engine
        } catch {
            throw AudioCaptureError.audioEngineFailed(error.localizedDescription)
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard self.stream === stream,
              type == .audio,
              CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }
        guard let pcmBuffer = makePCMBuffer(from: sampleBuffer) else {
            return
        }
        reportLevel(from: pcmBuffer)
        onAudioBuffer?(pcmBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard self.stream === stream else { return }
        onError?("系统音频监听已中断：\(error.localizedDescription)")
    }

    // MARK: - Helpers

    private func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return nil
        }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0 else { return nil }

        var asbd = asbdPtr.pointee
        guard let audioFormat = AVAudioFormat(streamDescription: &asbd),
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(numSamples)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(numSamples)

        // Query required AudioBufferList size
        var bufferListSizeNeeded = 0
        var status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard status == noErr, bufferListSizeNeeded > 0 else { return nil }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        let audioBufferListPtr = rawPtr.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let srcList = UnsafeMutableAudioBufferListPointer(audioBufferListPtr)
        let dstList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let count = min(srcList.count, dstList.count)
        for idx in 0..<count {
            guard let srcData = srcList[idx].mData, let dstData = dstList[idx].mData else { continue }
            let bytesToCopy = min(Int(srcList[idx].mDataByteSize), Int(dstList[idx].mDataByteSize))
            if bytesToCopy > 0 {
                memcpy(dstData, srcData, bytesToCopy)
                dstList[idx].mDataByteSize = UInt32(bytesToCopy)
            }
        }
        return pcmBuffer
    }

    private func reportLevel(from buffer: AVAudioPCMBuffer) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastLevelReportTime >= 0.06 else { return }
        lastLevelReportTime = now

        guard let floatData = buffer.floatChannelData else { return }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return }

        let samples = floatData[0]
        var sumSquares: Float = 0
        let step = max(1, frameLength / 256)
        var count = 0
        var i = 0
        while i < frameLength {
            let s = samples[i]
            sumSquares += s * s
            count += 1
            i += step
        }
        let rms = sqrt(sumSquares / Float(max(1, count)))
        // Map RMS nicely to 0...1 visual meter
        let normalized = min(1.0, max(0.0, rms * 6.0))
        onAudioLevel?(normalized)
    }
}
