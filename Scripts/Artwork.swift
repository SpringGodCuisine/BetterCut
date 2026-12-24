import AppKit

// Vector artwork for the app icon and the built-in, offline practice image.
typealias P = CGPoint
typealias R = CGRect
func ink(_ hex: Int, _ opacity: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: opacity)
}
func canvas(_ path: String, width: Int, height: Int, base: CGFloat, draw: () -> Void) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let cg = NSGraphicsContext.current!.cgContext
    cg.translateBy(x: 0, y: CGFloat(height))
    cg.scaleBy(x: CGFloat(width) / base, y: -CGFloat(width) / base)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
func path(_ pts: [(CGFloat,CGFloat)], close: Bool = true) -> NSBezierPath {
    let p = NSBezierPath()
    for (i,pt) in pts.enumerated() {
        if i == 0 { p.move(to: P(x: pt.0, y: pt.1)) } else { p.line(to: P(x: pt.0, y: pt.1)) }
    }
    if close { p.close() }
    p.lineJoinStyle = .round
    p.lineCapStyle = .round
    return p
}
func gradient(_ area: NSBezierPath, _ shades: [Int], _ start: P, _ end: P) {
    NSGraphicsContext.saveGraphicsState()
    area.addClip()
    NSGradient(colors: shades.map { ink($0) })!.draw(from: start, to: end, options: [.drawsBeforeStartingLocation,.drawsAfterEndingLocation])
    NSGraphicsContext.restoreGraphicsState()
}
func shadow(_ radius: CGFloat, _ offset: CGFloat, _ opacity: CGFloat) {
    let cg = NSGraphicsContext.current!.cgContext
    cg.setShadow(offset: CGSize(width: 0, height: -offset), blur: radius,
                 color: ink(0x00292F, opacity).cgColor)
}
func icon() {
    let square = NSBezierPath(roundedRect: R(x: 99,y: 99,width: 826,height: 826), xRadius: 188,yRadius: 188)
    NSGraphicsContext.saveGraphicsState()
    shadow(22,11,0.32); ink(0x05595C).setFill(); square.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(square, [0x49DED3,0x04B59F,0x007F79,0x005866], P(x: 162,y: 109),P(x: 790,y: 990))
    ink(0xFFFFFF,0.28).setStroke(); square.lineWidth = 6; square.stroke()
    NSGraphicsContext.saveGraphicsState()
    let center = NSBezierPath(roundedRect: R(x: 282,y: 282,width: 450,height: 450), xRadius: 80,yRadius: 80)
    ink(0x023F50,0.15).setFill(); center.fill()
    shadow(14,9,0.2)
    for i in 0..<3 {
        NSGraphicsContext.saveGraphicsState()
        let cg = NSGraphicsContext.current!.cgContext
        cg.translateBy(x: 512,y: 512)
        cg.rotate(by: CGFloat([0,1,-1][i]) * .pi/2)
        let arm = NSBezierPath()
        arm.move(to: P(x: -225,y: -60))
        arm.line(to: P(x: -225,y: -157))
        arm.curve(to: P(x: -157,y: -225), controlPoint1: P(x: -225,y: -199),controlPoint2: P(x: -199,y: -225))
        arm.line(to: P(x: -60,y: -225))
        arm.lineWidth = 68; arm.lineCapStyle = .round
        ink(0xF6FFFC).setStroke(); arm.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    shadow(18,12,0.38)
    let pointer = path([(471,451),(819,600),(674,645),(624,798)])
    pointer.lineWidth = 40
    ink(0xFFFFFF).set(); pointer.stroke(); pointer.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(pointer, [0xFFFFFF,0xCCFFF3], P(x: 516,y: 530),P(x: 688,y: 762))
}
var seed: UInt64 = 23
func rand() -> CGFloat {
    seed = seed &* 6364136223846793005 &+ 1
    return CGFloat(seed >> 32) / CGFloat(UInt32.max)
}
func printText(_ s: String, _ font: NSFont, _ letter: CGFloat, x: CGFloat, y: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    let cg = NSGraphicsContext.current!.cgContext
    cg.translateBy(x: x, y: y); cg.scaleBy(x: 1,y: -1)
    (s as NSString).draw(at:.zero, withAttributes:[.foregroundColor:ink(0xFFFCF1), .font:font, .kern:letter])
    NSGraphicsContext.restoreGraphicsState()
}
func scene() {
    let cg = NSGraphicsContext.current!.cgContext
    gradient(NSBezierPath(rect: R(x:0,y:0,width:1200,height:520)),
             [0xAEDDD6,0xFFE5B2,0xFFAE7C], .zero,P(x:0,y:343))
    ink(0xFFF6D1).setFill(); NSBezierPath(ovalIn:R(x:775,y:64,width:145,height:145)).fill()
    func ridge(_ pts: [(CGFloat,CGFloat)], _ tone: Int) {
        var rough: [(CGFloat,CGFloat)] = []
        for (a,b) in zip(pts,pts.dropFirst()) {
            for x in stride(from:a.0, to:b.0, by:3) {
                let v = (x-a.0)/(b.0-a.0)
                rough.append((x, a.1+(b.1-a.1)*v + rand()*3.2 + cos(x/8)*1.8))
            }
        }
        ink(tone).setFill()
        path(rough + [pts.last!, (1200,350),(0,350)]).fill()
    }
    ridge([(0,185),(415,120),(505,161),(622,118),(680,140),(727,177),(765,180),(818,214),(915,152),(991,132),(1200,190)],0xDBAB88)
    ridge([(0,67),(251,82),(398,136),(537,203),(614,172),(767,241),(845,235),(949,186),(1050,158),(1200,148)],0x84A7A0)
    ridge([(0,37),(193,70),(355,140),(446,149),(590,227),(775,272),(900,277),(1010,216),(1200,212)],0x4E898A)
    ridge([(0,0),(125,35),(217,92),(320,115),(510,215),(570,239),(726,307),(826,318),(1090,180),(1200,110)],0x226366)
    ridge([(0,34),(142,90),(286,191),(410,223),(500,290),(601,326),(840,355),(1050,255),(1150,200),(1200,180)],0x10434D)
    gradient(NSBezierPath(rect:R(x:0,y:332,width:1200,height:188)),
             [0xA7D5C3,0x57B7AE,0x21898C], P(x:0,y:332), P(x:0,y:525))
    for i in 0..<680 {
        let shiny = i > 500
        let y = rand() * 188
        let x = shiny ? (rand()-0.5)*(150+y*1.2)+850 : rand()*1200
        ink(shiny ? 0xFFF0C2 : (i%2 == 0 ? 0x075D69 : 0xF9FCF2),rand()*(shiny ? 0.66 : 0.4)).setFill()
        cg.fill(R(x:x,y:y+332,width:rand()*58+3,height:rand()*2.5+0.5))
    }
    for (x,y,size) in [(CGFloat(600),CGFloat(63),CGFloat(24)),(648,52,16),(688,75,11)] {
        let bird = path([(x-size,y-size*0.3),(x-0.35*size,y-size*0.2),(x,y+size*0.1),(x+size*0.38,y-size*0.42),(x+size,y-size*0.63)],close:false)
        bird.lineWidth = 4; ink(0x164B51).setStroke(); bird.stroke()
    }
    ink(0x164354).setFill(); path([(740,410),(901,406),(873,422),(760,422)]).fill()
    ink(0xFFFCDF).setFill(); path([(807,251),(807,394),(745,397)]).fill()
    ink(0xF65D38).setFill(); path([(817,233),(817,395),(892,391)]).fill()
    ink(0xFFC365).setFill(); path([(817,233),(817,395),(842,394)]).fill()
    for i in 0..<17 {
        ink(i%2 == 1 ? 0xFF6B46 : 0xFFC470,rand()*0.8).setFill()
        cg.fill(R(x:812+rand()*20,y:425+CGFloat(i)*4,width:rand()*52,height:2+rand()*2))
    }
    ink(0x103D46).setFill(); path([(0,397),(35,405),(94,433),(223,455),(235,470),(410,505),(446,520),(0,520)]).fill()
    for i in 0..<160 {
        let left = i<100
        let x = left ? rand()*264 : 1130+rand()*86
        let y = left ? 425+x*0.36 : 552-(x-1130)*0.55
        let h = (left ? 242-x*0.55 : 175)*(0.35+rand()*0.72)
        ink(i%3 == 0 ? 0x0B333D : 0x103E46).setFill()
        for j in 0...3 {
            let w = h * (0.046 + CGFloat(j)*0.025)
            let top = y-h + CGFloat(j)*0.18*h
            path([(x-w,top+h*0.45),(x,top),(x+w,top+h*0.45)]).fill()
        }
    }
    printText("山湖之间", NSFont.systemFont(ofSize:78,weight:.semibold), 7, x:88, y:252)
    printText("ALPINE   LAKES", NSFont.systemFont(ofSize:26,weight:.semibold), 6, x:93, y:295)
}
let dir = CommandLine.arguments[1]
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        try canvas("\(dir)/BetterCut.iconset/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png",
                   width:size*scale, height:size*scale, base:1024, draw:icon)
    }
}
try canvas("\(dir)/Sample.png",width:1800,height:780,base:1200,draw:scene)
