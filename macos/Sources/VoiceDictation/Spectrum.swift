import AVFoundation
import Accelerate

// 1024-sample Hann transform, identical edges, attack, release and DC rejection to VoiceLevels.kt.
final class Spectrum {
    let sampleRate:Double
    private let window = (0..<1024).map { 0.5-0.5*cos(2*Double.pi*Double($0)/1023) }
    private let edges = [70.0,150,260,440,730,1200,2000,3300,5500,10000]
    private var samples = Array(repeating:0.0,count:1024)
    private let zero = Array(repeating:0.0,count:1024)
    private var real = Array(repeating:0.0,count:1024)
    private var imaginary = Array(repeating:0.0,count:1024)
    private var count = 0
    private var levels = VoiceLevels()
    private let transform = vDSP_DFT_zop_CreateSetupD(nil,1024,.FORWARD)!
    init(rate:Double) { sampleRate = rate }
    deinit { vDSP_DFT_DestroySetupD(transform) }
    func accept(_ input:UnsafeBufferPointer<Float>,_ publish:(VoiceLevels)->Void) {
        for value in input {
            samples[count] = value.isFinite ? min(1,max(-1,Double(value))) : 0
            count += 1
            if count == 1024 {
                count = 0
                measure()
                publish(levels)
            }
        }
    }
    private func measure() {
        let mean = samples.reduce(0,+)/1024
        var energy = 0.0
        for i in samples.indices {
            let v = samples[i]-mean
            energy += v*v
            samples[i] = v*window[i]
        }
        vDSP_DFT_ExecuteD(transform,samples,zero,&real,&imaginary)
        func perceptual(_ rms:Double) -> Double {
            rms < 0.0018 ? 0 : min(1,max(0,(20*log10(rms)+55)/45))
        }
        func smooth(_ old:Double,_ target:Double) -> Double {
            let tau = target > old ? 0.045 : 0.18
            return old+(target-old)*(1-exp(-1024/sampleRate/tau))
        }
        let target = perceptual(sqrt(energy/1024))
        levels.volume = smooth(levels.volume,target)
        var power = Array(repeating:0.0,count:9)
        var band = 0
        for bin in 1..<512 {
            let hz = Double(bin)*sampleRate/1024
            while band < 9 && hz >= edges[band+1] { band += 1 }
            if band == 9 { break }
            if hz >= edges[band] { power[band] += real[bin]*real[bin]+imaginary[bin]*imaginary[bin] }
        }
        for i in 0..<9 {
            let rms = sqrt(power[i]*2/(1024*1024*0.375))
            levels.bands[i] = smooth(levels.bands[i],target == 0 ? 0 : perceptual(rms))
        }
        levels.measured = ProcessInfo.processInfo.systemUptime
    }
}

// One conversion and encoder path. Only a normalized level snapshot crosses into the UI.
final class CaptureWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var file:AVAudioFile?
    private let recovery:AudioRecovery
    private let converter:AVAudioConverter
    private let spectrum = Spectrum(rate:24000)
    private var latest = VoiceLevels()
    private var failed = false
    private var frames = 0
    // UI readers never wait for conversion, recovery writes or the AAC encoder.
    private let snapshotLock = NSLock()
    private var snapshot = (levels:VoiceLevels(),failed:false,capped:false)
    var state:(levels:VoiceLevels,failed:Bool,capped:Bool) {
        snapshotLock.withLock { snapshot }
    }
    private func publish() {
        snapshotLock.withLock { snapshot = (latest,failed,frames >= 24000*1800) }
    }
    init(url:URL,source:AVAudioFormat) throws {
        guard source.sampleRate > 0,source.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate:24000,channels:1),
              let converter = AVAudioConverter(from:source,to:format) else { throw CloudError.invalid }
        self.converter = converter
        recovery = try AudioRecovery(url)
        file = try AudioRecovery.encoder(url)
    }
    func accept(_ buffer:AVAudioPCMBuffer) {
        lock.withLock {
            guard !failed,file != nil else { return }
            do { try convert(buffer) } catch { failed = true }
            publish()
        }
    }
    private func convert(_ buffer:AVAudioPCMBuffer?) throws {
        guard let file else { return }
        let capacity = 2048+Int(ceil(Double(buffer?.frameLength ?? 0)*24000/converter.inputFormat.sampleRate))
        guard let output = AVAudioPCMBuffer(pcmFormat:converter.outputFormat,frameCapacity:AVAudioFrameCount(capacity)) else { throw CloudError.invalid }
        var sent = false
        var error:NSError?
        let status = converter.convert(to:output,error:&error) { _, flag in
            guard let buffer else { flag.pointee = .endOfStream; return nil }
            guard !sent else { flag.pointee = .noDataNow; return nil }
            sent = true
            flag.pointee = .haveData
            return buffer
        }
        guard status != .error,error == nil else { throw CloudError.invalid }
        let available = min(Int(output.frameLength),24000*1800-frames)
        guard available > 0,let data = output.floatChannelData?[0] else { return }
        output.frameLength = AVAudioFrameCount(available)
        try recovery.append(data,count:available)
        try file.write(from:output)
        frames += available
        spectrum.accept(UnsafeBufferPointer(start:data,count:available)) { latest = $0 }
    }
    func finish() -> Bool {
        lock.withLock {
            if !failed { do { try convert(nil) } catch { failed = true } }
            publish()
            file = nil
            recovery.close(finalized:!failed)
            return !failed && frames > 0
        }
    }
}

final class Microphone {
    private let engine = AVAudioEngine()
    let writer:CaptureWriter
    init(_ url:URL) throws {
        let node = engine.inputNode
        let format = node.outputFormat(forBus:0)
        let sink = try CaptureWriter(url:url,source:format)
        writer = sink
        node.installTap(onBus:0,bufferSize:1024,format:format) { buffer,_ in sink.accept(buffer) }
        do { try engine.start() }
        catch { node.removeTap(onBus:0); throw error }
    }
    func stop() -> Bool {
        engine.inputNode.removeTap(onBus:0)
        engine.stop()
        return writer.finish()
    }
    var running:Bool { engine.isRunning }
}

enum Recording {
    case mic(Microphone)
    case sample([VoiceLevels],Double,Double)
    @discardableResult func stop() -> Bool {
        if case .mic(let mic) = self { return mic.stop() }
        return true
    }
    func levels() -> VoiceLevels {
        switch self {
        case .mic(let mic): return mic.writer.state.levels
        case .sample(let list,let start,let step):
            let now = ProcessInfo.processInfo.systemUptime
            let index = max(0,Int((now-start)/step))
            guard index < list.count else { return VoiceLevels() }
            var value = list[index]
            value.measured = start+Double(index)*step
            return value
        }
    }
}
