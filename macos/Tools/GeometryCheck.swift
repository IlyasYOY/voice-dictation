import Foundation
import CoreGraphics

enum CloudError: Error { case invalid }

@main struct GeometryCheck {
    static func pixels(_ frame:CurrentFrame, _ size:Int, context:Bool = false, dark:Bool = false) -> Data {
        let c = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:4*size,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let rect = CGRect(x:0,y:0,width:size,height:size)
        c.clear(rect)
        frame.draw(c,in:rect,context:context,dark:dark)
        return Data(bytes:c.data!,count:4*size*size)
    }
    static func checkReducedMotion() {
        let phases:[Phase] = [.idle,.record,.recognize,.local,.check,.edit,.inserted,.error]
        for size in [46,312] {
            var results = Set<Data>()
            var frame = CurrentFrame()
            for phase in phases {
                frame.state = phase
                frame.advance(dt:0.03,now:1,levels:VoiceLevels(),reduced:true)
                let still = pixels(frame,size)
                let light = pixels(frame,size,context:true)
                let dark = pixels(frame,size,context:true,dark:true)
                if phase == .idle {
                    // Android paints two 3.8%-wide strokes at +/-46.3% of the width.
                    for (image, color) in [(light,[83,50,116]),(dark,[216,184,255])] {
                        for fraction in [0.037,0.963] {
                            let index = 4*((size/2)*size + Int(Double(size)*fraction))
                            precondition(image[index+3] > 170)
                            for c in 0..<3 {
                                let actual = Int(image[index+c])*255/Int(image[index+3])
                                precondition(abs(actual-color[c]) < 4)
                            }
                        }
                    }
                } else {
                    precondition(light == still && dark == still)
                }
                if phase == .inserted {
                    let offset = ((size/2)*size + size/2)*4
                    precondition(still[offset+1] > still[offset] && still[offset+1] > still[offset+2])
                }
                for i in 1...30 {
                    let now = 1+Double(i)/30
                    let loud = VoiceLevels(volume:1,bands:Array(repeating:1,count:9),measured:now)
                    frame.advance(dt:1.0/30,now:now,levels:loud,reduced:true)
                }
                precondition(still == pixels(frame,size))
                precondition(results.insert(still).inserted)
            }
        }
        print("PASS idle Android brackets in light and dark themes, reduced motion, stable pixels and 8 distinct states at 46 and 312 points")
    }
    static func checkDelivery(bufferSize:Int) {
        // Same tone, short syllable and pauses, delivered evenly or in 100 ms bursts.
        let analyzer = Spectrum(rate:24000)
        var levels = VoiceLevels()
        var raw = CurrentFrame(), display = CurrentFrame()
        raw.state = .record
        display.state = .record
        var end = bufferSize
        var rawPeak = 0.0, displayPeak = 0.0
        func jump(_ a:CurrentFrame,_ b:CurrentFrame) -> Double {
            (0..<72).map { i in
                let angle = Double(i) * .pi / 36
                return abs(a.radius(angle,0)-b.radius(angle,0))
            }.max()!
        }
        for tick in 1...90 {
            let now = 10+Double(tick)/30
            while end <= tick*800 {
                let pcm:[Float] = ((end-bufferSize)..<end).map { i in
                    let voiced = (12000..<24000).contains(i) || (36000..<39600).contains(i)
                    return voiced ? Float(0.22*sin(2*Double.pi*440*Double(i)/24000)) : 0
                }
                pcm.withUnsafeBufferPointer { input in
                    analyzer.accept(input) { levels = $0; levels.measured = 10+Double(end)/24000 }
                }
                end += bufferSize
            }
            let before = raw, previous = display
            raw.advance(dt:1/30,now:now,levels:levels,reduced:false)
            display.advanceDisplay(dt:1/30,now:now,levels:levels,reduced:false)
            if before.volume == 0 && raw.volume > 0 {
                precondition(display.volume > 0.4*raw.volume,"Delayed onset")
            }
            rawPeak = max(rawPeak,jump(before,raw))
            displayPeak = max(displayPeak,jump(previous,display))
        }
        precondition(displayPeak < 0.75*rawPeak)
        print("PASS buffer=\(bufferSize) peak outer radius step raw=\(rawPeak) display=\(displayPeak)")
    }
    static func checkDisplayTiming() {
        var frame = CurrentFrame()
        frame.state = .record
        var loud = VoiceLevels(volume:0.8,bands:Array(repeating:0.8,count:9))
        for tick in 1...12 {
            let start = 10+Double(tick)/30
            // An update arrives during the read. Sample the display clock after it.
            loud.measured = tick == 10 ? start+0.001 : start-0.01
            frame.advanceDisplay(dt:1/30,now:start+0.002,levels:loud,reduced:false)
            if tick >= 9 { precondition(frame.volume > 0.79) }
        }
        for tick in 1...10 {
            frame.advanceDisplay(dt:1/30,now:loud.measured+Double(tick)/30,levels:loud,reduced:false)
            if tick == 6 { precondition(abs(frame.volume-0.4) < 0.001) }
        }
        precondition(frame.volume == 0)
        frame.advanceDisplay(dt:1/30,now:12,levels:VoiceLevels(volume:1,measured:12),reduced:false)
        precondition(frame.volume > 0)
        frame.state = .idle
        frame.state = .record
        frame.advanceDisplay(dt:1/30,now:13,levels:VoiceLevels(measured:13),reduced:false)
        precondition(frame.volume == 0)
        print("PASS continuous levels, stale fade and restart")
    }
    static func main() {
        checkReducedMotion()
        checkDelivery(bufferSize:1024)
        checkDelivery(bufferSize:2400)
        checkDisplayTiming()
        let analyzer = Spectrum(rate:24000)
        var frame = CurrentFrame()
        frame.state = .record
        var rows = 0
        var maxLevel = 0.0
        var maxRadius = 0.0
        while let line = readLine() {
            let ref = line.split(separator:" ").compactMap { Double($0) }
            precondition(ref.count == 12 + 6*72)
            let pcm = (0..<1024).map { Float(0.035*sin(2*Double.pi*ref[0]*Double($0)/24000)) }
            pcm.withUnsafeBufferPointer { input in
                analyzer.accept(input) { levels in
                    for (i,v) in ([levels.volume]+levels.bands).enumerated() {
                        maxLevel = max(maxLevel,abs(v-ref[2+i]))
                    }
                    frame.advance(dt:1.0/30,now:levels.measured+ref[1]/1000,levels:levels,reduced:false)
                    for i in 0..<432 {
                        let r = frame.radius(Double(i%72)*2 * .pi / 72, Double(i/72))
                        maxRadius = max(maxRadius,abs(r-ref[12+i]))
                    }
                    rows += 1
                }
            }
        }
        print("frames=\(rows), levels=\(rows*10), radii=\(rows*432), max errors \(maxLevel), \(maxRadius)")
        precondition(rows == 60 && maxLevel < 0.00001 && maxRadius < 0.00001)
        print("PASS Android Kotlin vs macOS Swift")
    }
}
