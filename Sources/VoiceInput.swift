import AVFoundation
import Foundation
import Speech

/// Records from the microphone and transcribes live with Apple's speech
/// recognizer (on-device when the Mac supports it).
final class VoiceInput: ObservableObject {
    enum State: Equatable { case idle, recording, sending, failed(String) }

    @Published var state: State = .idle
    @Published var transcript = ""
    @Published var level: Float = 0          // 0…1, for the recording animation
    @Published var lastQuestion = ""         // last thing asked by voice (for "explain more")
    var lastSessionId = ""

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

    // Text from segments the recognizer already finished (it starts a new
    // segment, or ends the task, after a pause in speech).
    private var committed = ""
    private var current = ""
    private var listening = false
    private var failStreak = 0          // restarts that produced no text
    private let lock = NSLock()
    private var liveRequest: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.lock(); defer { lock.unlock() }; return request }
        set { lock.lock(); request = newValue; lock.unlock() }
    }

    func start() {
        transcript = ""; committed = ""; current = ""; failStreak = 0
        requestPermissions { [weak self] ok, why in
            guard let self else { return }
            guard ok else { self.state = .failed(why); return }
            do { try self.begin(); self.state = .recording }
            catch { self.state = .failed("Mic error: \(error.localizedDescription)") }
        }
    }

    /// Stop listening and return the final text (empty if nothing was heard).
    func stop() -> String {
        listening = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        liveRequest?.endAudio()
        task?.finish()
        liveRequest = nil; task = nil
        level = 0
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        _ = stop()
        transcript = ""
        state = .idle
    }

    private func begin() throws {
        guard let recognizer, recognizer.isAvailable else {
            throw NSError(domain: "Voice", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognition unavailable"])
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buf, _ in
            self?.liveRequest?.append(buf)
            // Rough loudness for the UI.
            if let ch = buf.floatChannelData?[0] {
                let n = Int(buf.frameLength)
                var sum: Float = 0
                for i in stride(from: 0, to: n, by: 8) { sum += abs(ch[i]) }
                let avg = sum / Float(max(1, n / 8))
                DispatchQueue.main.async { self?.level = min(1, avg * 12) }
            }
        }
        engine.prepare()
        try engine.start()
        listening = true
        startRecognition()
    }

    /// One recognition task. When it finishes after a pause, keep its text and
    /// start another so you can keep talking.
    private func startRecognition() {
        guard listening, let recognizer else { return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        liveRequest = req

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.listening, self.liveRequest === req else { return }
                if let result {
                    self.failStreak = 0
                    let text = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.commit(text)
                    } else {
                        // Some macOS versions silently start a new segment after a pause:
                        // the partial text drops back to just the new words.
                        if self.looksLikeNewSegment(old: self.current, new: text) { self.commit(self.current) }
                        self.current = text
                    }
                    self.publish()
                }
                if result?.isFinal == true || error != nil {
                    if error != nil { self.commit(self.current); self.publish() }
                    // Restart after a beat so continued speech is still heard.
                    if result == nil { self.failStreak += 1 }
                    let delay = self.failStreak > 3 ? 1.0 : 0.05
                    guard self.failStreak < 30 else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.startRecognition() }
                }
            }
        }
    }

    private func commit(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { committed = committed.isEmpty ? t : committed + " " + t }
        current = ""
    }

    private func publish() {
        transcript = [committed, current].filter { !$0.isEmpty }.joined(separator: " ")
    }

    func looksLikeNewSegment(old: String, new: String) -> Bool {
        guard !old.isEmpty, !new.isEmpty else { return false }
        let oldFirst = old.split(separator: " ").first?.lowercased()
        let newFirst = new.split(separator: " ").first?.lowercased()
        return Double(new.count) < Double(old.count) * 0.6 && oldFirst != newFirst
    }

    private func requestPermissions(_ done: @escaping (Bool, String) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { mic in
            guard mic else {
                DispatchQueue.main.async { done(false, "Microphone access is off (System Settings → Privacy → Microphone)") }
                return
            }
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async {
                    status == .authorized
                        ? done(true, "")
                        : done(false, "Speech recognition is off (System Settings → Privacy → Speech Recognition)")
                }
            }
        }
    }
}
