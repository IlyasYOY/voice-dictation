import AppKit

// Port of Android CurrentDrawable, CurrentGeometry and SoftCurrentPalette.
// Both hosts draw the same frame on one monotonic clock. The Dock keeps the launcher artwork.
enum Phase {
    case idle, record, recognize, local, check, edit, inserted, copyReady, notice, error
    var processing: Bool { [.recognize,.local,.check,.edit].contains(self) }
    var colors:[Int] {
        switch self {
        case .record: return [0x9459E0,0x8744D6,0x843FE0,0x934FE9,0xA060EF,0xAD73F3,0x281043]
        case .error: return [0xD54054,0xC82D46,0xDE3851,0xE84A61,0xEE6377,0xF17C8B,0x4B0713]
        case .inserted,.copyReady: return [0x209851,0x1DA75C,0x2BB96A,0x42CB7E,0x5DD893,0x77E5A7,0x083B23]
        case .recognize,.edit,.check:
            return [0xA56B00,0xB97D00,0xCA9009,0xD99F18,0xE5AE2C,0xF0BD45,0x493000]
        case .local: return [0x348D7A,0x449D8A,0x58AE9B,0x6CBCAB,0x84CFC0,0x9ADCCE,0x153932]
        default: return [0x8A8793,0x9F9CA8,0xAAA7B1,0xB5B2BC,0xC1BEC7,0xCCC9D1,0x403B49]
        }
    }
}

private func blend(_ a:Int,_ b:Int,_ amount:Double) -> Int {
    var result = 0
    for shift in [16,8,0] {
        let start = Double((a >> shift) & 255)
        let end = Double((b >> shift) & 255)
        result |= Int(start*(1-amount)+end*amount) << shift
    }
    return result
}
private func rgb(_ hex:Int, _ alpha:Double = 1) -> CGColor {
    CGColor(colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!,components:[Double(hex >> 16)/255,Double((hex >> 8)&255)/255,Double(hex&255)/255,alpha])!
}
private func smooth(_ x:Double) -> Double { let t = min(1,max(0,x)); return t*t*(3-2*t) }

struct VoiceLevels {
    var volume = 0.0
    var bands = Array(repeating:0.0,count:9)
    var measured = 0.0
    func at(_ height:Double) -> Double {
        let p = min(1,max(0,height))*8
        let low = min(7,Int(p))
        let t = smooth(p-Double(low))
        return bands[low]*(1-t)+bands[low+1]*t
    }
}

struct CurrentFrame {
    var state:Phase = .idle {
        didSet {
            if state != oldValue {
                previous = colors
                pigment = 0
                spectrum = VoiceLevels()
                freshness = 0
            }
        }
    }
    private var colors = Phase.idle.colors
    private var previous = Phase.idle.colors
    private var pigment = 1.0
    private var phase = 0.0
    private var voicePhase = 0.0
    private var energy = 0.12
    private var edit = 0.0
    private var editTime = 0.0
    private var spectrum = VoiceLevels()
    private var freshness = 0.0
    var volume:Double { spectrum.volume*freshness }

    // A single tap callback can deliver several FFT windows. Ease the visible
    // values toward the latest one, keeping its original expiry time.
    mutating func advanceDisplay(dt:Double,now:Double,levels:VoiceLevels,reduced:Bool) {
        var next = levels
        if state == .record && !reduced && levels.measured > 0 {
            let amount = 1-exp(-min(0.064,max(0,dt))/0.045)
            // Apply the stale fade only once while holding the same reading.
            let scale = levels.measured == spectrum.measured ? 1 : freshness
            let start = spectrum.volume*scale
            next.volume = start+(levels.volume-start)*amount
            for i in next.bands.indices {
                let previous = spectrum.bands[i]*scale
                next.bands[i] = previous+(levels.bands[i]-previous)*amount
            }
        }
        advance(dt:dt,now:now,levels:next,reduced:reduced)
    }

    mutating func advance(dt:Double,now:Double,levels:VoiceLevels,reduced:Bool) {
        if reduced {
            colors = state.colors
            spectrum = VoiceLevels()
            freshness = 0
            edit = state == .edit ? 1 : 0
            editTime = edit*2
            return
        }
        let step = max(0,min(0.064,dt))
        let target = state == .recognize || state == .local ? 0.48 : 0.12
        energy += (target-energy)*(1-exp(-step*4))
        pigment = 1-(1-pigment)*exp(-step*10)
        if pigment > 0.999 { pigment = 1 }
        colors = zip(previous,state.colors).map { blend($0,$1,pigment) }
        spectrum = state == .record ? levels : VoiceLevels()
        let age = now-spectrum.measured
        freshness = age < 0 || spectrum.measured == 0 ? 0 : min(1,max(0,1-(age-0.1)/0.2))
        voicePhase += step*volume*7
        phase += step*(0.28+energy*3.4)
        if state == .edit {
            edit = min(1,edit+step/0.28)
            editTime = min(2,editTime+step)
        } else {
            edit = max(0,edit-step/0.18)
            if edit == 0 { editTime = 0 }
        }
    }
    func radius(_ angle:Double,_ layer:Double) -> Double {
        let calm = 0.065*sin(3*angle+phase*0.75+layer*0.18)+0.045*cos(2*angle-phase*0.48)
        let local = spectrum.at((1-sin(angle))*0.5)*freshness
        let drive = 0.22*volume+0.78*local
        let wave = 0.65*sin(3*angle+voicePhase+layer*0.16)+0.35*cos(5*angle-voicePhase*0.63+layer*0.12)
        return min(1.22,max(0.78,1+calm*(1-0.65*drive)+0.18*drive*wave))
    }
    func draw(_ c:CGContext,in bounds:CGRect,context:Bool = false,dark:Bool = false) {
        let size = min(bounds.width,bounds.height)
        guard size > 0 else { return }
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x:bounds.midX,y:bounds.midY)
        c.scaleBy(x:size,y:size)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        let space = CGColorSpace(name:CGColorSpace.sRGB)!
        for i in 0..<6 {
            let layer = Double(i)
            let base = colors[i]
            let dx = sin(phase+layer*0.7)*0.007
            let dy = cos(phase*0.65+layer*0.5)*0.007
            let points = (0..<72).map { index -> CGPoint in
                let angle = Double(index)*2*Double.pi/72
                let r = (0.40-layer*0.019)*radius(angle,layer)
                return CGPoint(x:r*cos(angle)+dx,y:r*0.97*sin(angle)+dy)
            }
            func mid(_ i:Int) -> CGPoint {
                let a = points[i],b = points[(i+1)%72]
                return CGPoint(x:(a.x+b.x)/2,y:(a.y+b.y)/2)
            }
            c.saveGState()
            c.beginPath()
            c.move(to:mid(71))
            for j in points.indices { c.addQuadCurve(to:mid(j),control:points[j]) }
            c.closePath()
            c.clip()
            let stops = [rgb(base),rgb(blend(base,0xfcf9ff,0.07)),rgb(base)]
            let gradient = CGGradient(colorsSpace:space,colors:stops as CFArray,locations:[0,0.55,1])!
            let travel = sin(phase*0.6)*0.15
            c.drawLinearGradient(gradient,start:CGPoint(x:travel-0.45,y:-0.35),end:CGPoint(x:travel+0.45,y:0.4),
                                 options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
            c.restoreGState()
        }
        let ink = colors[6]
        if state == .inserted {
            c.setStrokeColor(rgb(ink)); c.setLineWidth(0.036)
            c.move(to:CGPoint(x:-0.107,y:0.002))
            c.addLine(to:CGPoint(x:-0.034,y:0.075))
            c.addLine(to:CGPoint(x:0.115,y:-0.075))
            c.strokePath()
            return
        }
        if state == .copyReady {
            c.setStrokeColor(rgb(ink)); c.setLineWidth(0.029)
            c.addPath(CGPath(roundedRect:CGRect(x:-0.106,y:-0.065,width:0.212,height:0.203),cornerWidth:0.022,cornerHeight:0.022,transform:nil))
            c.addPath(CGPath(roundedRect:CGRect(x:-0.057,y:-0.124,width:0.114,height:0.059),cornerWidth:0.017,cornerHeight:0.017,transform:nil))
            for y in [0.009,0.067] {
                c.move(to:CGPoint(x:-0.048,y:y)); c.addLine(to:CGPoint(x:0.048,y:y))
            }
            c.strokePath()
            return
        }
        if state == .check {
            c.setFillColor(rgb(ink))
            for i in -1...1 { c.fillEllipse(in:CGRect(x:Double(i)*0.105-0.025,y:-0.025,width:0.05,height:0.05)) }
            return
        }
        let reveal = smooth(edit)
        c.setLineWidth(max(1/size,0.006))
        c.setStrokeColor(rgb(ink,1-reveal))
        let amplitude = 0.075+energy*0.035+volume*0.065
        if reveal < 1 {
            for line in 0..<4 {
                for i in 0...64 {
                    let t = Double(i)/64
                    let y = sin(t*Double.pi*2+Double(line)*0.48+phase*0.45)*sin(t*Double.pi)*amplitude
                    let pt = CGPoint(x:(t-0.5)*0.48,y:y)
                    if i == 0 { c.move(to:pt) } else { c.addLine(to:pt) }
                }
                c.strokePath()
            }
        }
        if reveal > 0 {
            let settle = smooth((editTime-0.20)/0.58)
            let pulse = editTime < 0.78 ? 1 : 0.94+0.06*sin(phase*3.2)
            let sweep = (editTime-0.22)/0.56
            c.setLineWidth(max(1.3/size,0.027))
            for row in 0..<3 {
                let stagger = (1-settle)*Double(row-1)*0.048
                let left = -0.19+stagger
                let right = (row == 2 ? 0.115 : 0.19)-stagger*(row == 1 ? 1.4 : 0.5)
                let y = Double(row-1)*0.122
                c.setStrokeColor(rgb(ink,reveal*pulse))
                c.move(to:CGPoint(x:left,y:y)); c.addLine(to:CGPoint(x:right,y:y)); c.strokePath()
                if sweep > 0 && sweep < 1 {
                    let at = left+(right-left)*sweep
                    c.setStrokeColor(rgb(blend(ink,0xfcf9ff,0.62),reveal*sin(Double.pi*sweep)))
                    c.move(to:CGPoint(x:max(left,at-0.04),y:y)); c.addLine(to:CGPoint(x:min(right,at+0.04),y:y)); c.strokePath()
                }
            }
        }
        if state == .local {
            c.setFillColor(rgb(0x144c43))
            c.addPath(CGPath(roundedRect:CGRect(x:0.16,y:0.16,width:0.26,height:0.26),cornerWidth:0.05,cornerHeight:0.05,transform:nil))
            c.fillPath()
            c.setStrokeColor(rgb(0xa0f0dc)); c.setLineWidth(max(1.4/size,0.009))
            c.addPath(CGPath(roundedRect:CGRect(x:0.218,y:0.235,width:0.144,height:0.094),cornerWidth:0.01,cornerHeight:0.01,transform:nil))
            c.move(to:CGPoint(x:0.2,y:0.348)); c.addLine(to:CGPoint(x:0.38,y:0.348)); c.strokePath()
        }
        if context && state == .idle {
            // Android CurrentDrawable.drawContextBrackets, in units of mark width.
            c.setStrokeColor(rgb(dark ? 0xD8B8FF : 0x533274))
            c.setLineWidth(max(1.4/size,0.038))
            for side in [-1.0,1.0] {
                let inner = side * 0.397, outer = side * 0.463
                c.move(to:CGPoint(x:inner,y:-0.22))
                c.addQuadCurve(to:CGPoint(x:outer,y:-0.145),control:CGPoint(x:outer,y:-0.22))
                c.addLine(to:CGPoint(x:outer,y:0.145))
                c.addQuadCurve(to:CGPoint(x:inner,y:0.22),control:CGPoint(x:outer,y:0.22))
                c.strokePath()
            }
        }
    }
}
