// Flytrap/Services/TranscriptionService.swift
import Speech
import AVFoundation

protocol TranscriptionDelegate: AnyObject {
    func transcriptionDidUpdate(text: String)
    func transcriptionDidFinish(finalText: String)
    func transcriptionDidFail(error: Error)
    func transcriptionAudioLevel(_ level: Float)
}

protocol TranscriptionProvider {
    var isListening: Bool { get }
    var delegate: TranscriptionDelegate? { get set }
    func startListening() throws
    func stopListening()
}

final class MacOSDictationService: NSObject, TranscriptionProvider {
    weak var delegate: TranscriptionDelegate?
    // KNOT-HOOK: read dictation locale from settings instead of hardcoding en-US
    var localeIdentifierProvider: (() -> String)?
    private var speechRecognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var pendingCleanupWorkItem: DispatchWorkItem?
    private var lastLevelTime: CFAbsoluteTime = 0
    private var sessionID: UInt64 = 0
    private var hasInstalledTap = false

    private(set) var isListening = false

    func startListening() throws {
        guard Permissions.checkSpeechRecognition() == .granted else {
            throw TranscriptionError.permissionDenied
        }

        // Clean up any previous session without triggering cancel errors
        if isListening || hasInstalledTap || recognitionRequest != nil || recognitionTask != nil {
            cleanupAudio()
        }

        // KNOT-HOOK: initialize recognizer using configured dictation language
        let localeID = localeIdentifierProvider?() ?? "zh-CN"
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer else {
            throw TranscriptionError.setupFailed
        }
        speechRecognizer = recognizer

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = false
        recognitionRequest = request

        let inputNode = audioEngine.inputNode

        // Use the native format from the input node — avoids sample rate mismatches
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0 && recordingFormat.channelCount > 0 else {
            recognitionRequest = nil
            throw TranscriptionError.setupFailed
        }

        sessionID &+= 1
        let currentSessionID = sessionID

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: recordingFormat) { [weak self] buffer, _ in
            request.append(buffer)

            // Calculate RMS audio level, throttled to ~30fps
            guard let self = self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            guard now - self.lastLevelTime > 0.016 else { return }
            self.lastLevelTime = now

            guard let channelData = buffer.floatChannelData?[0] else { return }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<frameLength {
                sum += channelData[i] * channelData[i]
            }
            let rms = sqrt(sum / Float(frameLength))
            // Gate out background noise, then scale with a curve for more range
            let gated = rms < 0.0015 ? Float(0) : rms
            let scaled = sqrt(min(1.0, gated * 25)) // sqrt curve gives more midrange
            let level = scaled
            self.delegate?.transcriptionAudioLevel(level)
        }
        hasInstalledTap = true

        do {
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            cleanupAudio()
            throw error
        }
        isListening = true

        recognitionTask = speechRecognizer?.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self, self.sessionID == currentSessionID else { return }

                if let result = result {
                    let text = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.delegate?.transcriptionDidFinish(finalText: text)
                        self.cleanupAudio()
                        return
                    } else {
                        self.delegate?.transcriptionDidUpdate(text: text)
                    }
                }

                if let error = error as? NSError {
                    // Code 301 = user canceled, not a real error
                    if error.domain == "kLSRErrorDomain" && error.code == 301 {
                        return
                    }
                    self.delegate?.transcriptionDidFail(error: error)
                    self.cleanupAudio()
                }
            }
        }
    }

    func stopListening() {
        // End the audio stream gracefully so the recognizer can finalize.
        recognitionRequest?.endAudio()

        // Allow up to 1.5s for the final transcript; cleanupAudio() also runs
        // immediately once result.isFinal arrives.
        let stoppingSessionID = sessionID
        pendingCleanupWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.sessionID == stoppingSessionID else { return }
            self.cleanupAudio()
        }
        pendingCleanupWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
    }

    private func cleanupAudio() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.cleanupAudio()
            }
            return
        }
        sessionID &+= 1
        pendingCleanupWorkItem?.cancel()
        pendingCleanupWorkItem = nil
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if hasInstalledTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
    }
}

enum TranscriptionError: Error {
    case permissionDenied
    case setupFailed
}
