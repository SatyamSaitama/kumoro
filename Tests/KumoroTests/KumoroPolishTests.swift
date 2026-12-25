import AppKit
import AVFoundation
import SwiftUI
import Testing
@testable import Kumoro

@MainActor
@Suite struct KumoroPolishTests {
    @Test func orbRespondsToQuietAndLoudBuffersThenSettles() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        buffer.frameLength = 1024
        let channel = try #require(buffer.floatChannelData?[0])
        let detector = SnapDetector()
        let meter = KumoroOrbMeter()
        var time = 0.0
        func feed(_ amplitude: Float, count: Int) {
            for i in 0..<1024 { channel[i] = amplitude * sin(Float(i) * 0.03) }
            for _ in 0..<count {
                meter.update(detector.feed(buffer).0, at: time)
                time += 1024.0 / 48000
            }
        }
        feed(0.0004, count: 4)
        #expect(meter.strength == 0)
        feed(0.005, count: 3)
        let soft = meter.strength
        #expect(soft > 0.3)
        feed(0.05, count: 4)
        let loud = meter.strength
        #expect(loud > 0.85 && loud <= 1)
        feed(0, count: 2)
        #expect(meter.strength < loud && meter.strength > soft)
        feed(0, count: 32)
        #expect(meter.strength == 0)
        feed(0.1, count: 2)
        meter.reset()
        #expect(meter.strength == 0)
        #expect(KumoroPrefsIndex.search("glow").contains { $0.id == "appearance.voiceGlow" })
    }

    @Test func renderSpeechResponse() throws {
        let strip = HStack(spacing: 18) {
            ForEach([0.0, 0.4, 0.95], id: \.self) { level in
                KumoroOrb(phase: .listening, level: CGFloat(level), size: 32)
            }
        }.padding(12).background(Color(white: 0.13))
        let renderer = ImageRenderer(content: strip)
        renderer.scale = 3
        let image = try #require(renderer.nsImage)
        #expect(image.size.height == 64)
        if let directory = ProcessInfo.processInfo.environment["KUMORO_POLISH_PREVIEW"],
           let data = image.tiffRepresentation, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("speech.png"))
        }
    }

    @Test func readyCueFiresOnceOnlyAfterAudioArrives() {
        let start = ContinuousClock.now
        var connection = KumoroVoiceConnection()
        connection.begin(at: start)
        #expect(connection.pending)
        #expect(connection.connected(at: start.advanced(by: .milliseconds(80))) == .listenStart)
        #expect(!connection.pending)
        #expect(connection.connected(at: start.advanced(by: .seconds(1))) == nil)
        connection.begin(at: start)
        #expect(connection.connected(at: start.advanced(by: .milliseconds(450))) == .ready)
        connection.begin(at: start)
        connection.cancel()
        #expect(connection.connected(at: start.advanced(by: .seconds(2))) == nil)
    }

    @Test func flightLeavesAndReturnsToCloudAcrossDisplays() {
        let cloud = CGPoint(x: 640, y: 60)
        let target = CGPoint(x: -240, y: 730)
        let out = KumoroFlight(start: cloud, end: target, began: 0, returning: false)
        let back = KumoroFlight(start: target, end: cloud, began: 1, returning: true)
        #expect(out.position(-1) == cloud)
        #expect(out.position(1) == target)
        #expect(back.position(1) == target)
        #expect(back.position(2) == cloud)
        #expect(out.position(out.duration / 2).x < 200)
        #expect(back.position(1 + back.duration / 2).x > 200)
    }

    @Test func arrowTurnsAfterLeavingAndLandsOnTheTip() throws {
        let home = KumoroFlight.Pose(fraction: 0)
        let early = KumoroFlight.Pose(fraction: 0.15)
        let mid = KumoroFlight.Pose(fraction: 0.49)
        let landed = KumoroFlight.Pose(fraction: 1)
        #expect(home.degrees == 135 && early.degrees == home.degrees)
        #expect(home.scale == early.scale)
        #expect(mid.degrees > 180 && mid.degrees < landed.degrees)
        #expect(landed.degrees == 235)
        let tip = KumoroPointer.path(scale: landed.scale).boundingBoxOfPath.maxX
        let radians = landed.degrees * .pi / 180
        #expect(abs(landed.offset.x + tip * cos(radians)) < 0.01)
        #expect(abs(landed.offset.y + tip * sin(radians)) < 0.01)
        let back = KumoroFlight(start: .zero, end: .zero, began: 1, returning: true)
        #expect(KumoroFlight.Pose(fraction: back.fraction(0)).degrees == landed.degrees)
        #expect(KumoroFlight.Pose(fraction: back.fraction(1)).degrees == home.degrees)
        if let directory = ProcessInfo.processInfo.environment["KUMORO_POLISH_PREVIEW"] {
            let strip = HStack(spacing: 8) {
                ForEach([0.0, 0.18, 0.34, 0.49, 0.65, 0.8, 1.0], id: \.self) { fraction in
                    Canvas { gc, _ in
                        let pose = KumoroFlight.Pose(fraction: fraction)
                        gc.translateBy(x: 20, y: 20)
                        gc.rotate(by: .degrees(pose.degrees))
                        KumoroPointer.draw(in: &gc, scale: pose.scale, contrast: pose.contrast)
                    }.frame(width: 40, height: 40)
                }
            }.padding(8).background(Color(white: 0.82))
            let renderer = ImageRenderer(content: strip)
            renderer.scale = 2
            let data = try #require(renderer.nsImage?.tiffRepresentation)
            let png = try #require(NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("cursor-turn.png"))
        }
    }

    @Test func interruptedFlightContinuesWithoutJumpAndClearsOnStop() {
        let state = KumoroCursorFeedback()
        state.fly(to: CGPoint(x: 400, y: 500), from: .zero, now: 0)
        let here = state.flight?.position(0.1)
        let fraction = state.flight?.progress(0.1)
        state.fly(to: CGPoint(x: 30, y: 30), from: .zero, now: 0.1)
        #expect(state.away)
        #expect(state.flight?.start == here)
        #expect(state.flight?.launchFraction == fraction)
        state.clear()
        #expect(!state.away)
        #expect(state.flight == nil)
    }

    @Test func onlyTheDisplayContainingTheTipDrawsTheHighlight() {
        let left = CGRect(x: -1280, y: 180, width: 1280, height: 900)
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let tip = CGPoint(x: -30, y: 35)
        #expect(KumoroAgentCursor.localPoint(tip, screen: left, primaryHeight: 1080) == CGPoint(x: 1250, y: 35))
        #expect(KumoroAgentCursor.localPoint(tip, screen: main, primaryHeight: 1080) == nil)
        #expect(KumoroAgentCursor.localPoint(.zero, screen: left, primaryHeight: 1080) == nil)
        let above = CGRect(x: 0, y: 1080, width: 900, height: 600)
        #expect(KumoroAgentCursor.localPoint(CGPoint(x: 2, y: -30), screen: above, primaryHeight: 1080) == CGPoint(x: 2, y: 570))
    }

    @Test func kumorosCursorNeverFollowsTheMouse() {
        let state = KumoroCursorFeedback()
        state.receive(.leftMouseDown, at: .zero)
        #expect(state.sample == nil, "nothing shows while the overlay is hidden")
        state.visible = { true }
        state.receive(.mouseMoved, at: CGPoint(x: 900, y: 500))
        #expect(state.sample == nil && state.flight == nil)
        state.receive(.leftMouseDown, at: .zero)
        #expect(state.sample?.kind == .down)
        let end = CGPoint(x: 34, y: 9)
        state.receive(.leftMouseUp, at: end)
        #expect(state.sample?.kind == .release && state.sample?.point == end)
        state.clear()
        #expect(state.sample == nil)
    }

    @Test func flightsSlipPastAndSettleAndLongOnesTakeLonger() {
        let short = KumoroFlight(start: .zero, end: CGPoint(x: 200, y: 0), began: 0, returning: false)
        let long = KumoroFlight(start: .zero, end: CGPoint(x: 1800, y: 0), began: 0, returning: false)
        #expect(short.duration < long.duration && long.duration < 0.5)
        #expect(KumoroFlight(start: .zero, end: CGPoint(x: 1800, y: 0), began: 0, returning: false, speed: 2).duration < short.duration)
        let xs = stride(from: 0.0, through: 1, by: 0.01).map { short.position(short.duration * $0).x }
        #expect(xs.max()! > 200 && xs.max()! < 212 && xs.last == 200)
        #expect(short.lean(0) == 0 && abs(short.lean(short.duration)) < 0.001)
    }

    @Test func pointerPreferenceIsDiscoverable() {
        #expect(KumoroPrefsIndex.search("halo").contains { $0.id == "appearance.pointer" })
    }

    @Test func compactControlFitsInBothAppearances() throws {
        let session = KumoroSession(engine: .local, localModel: nil)
        for dark in [false, true] {
            let view = KumoroControlView(session: session)
                .environment(\.colorScheme, dark ? .dark : .light)
                .padding(12)
                .background(Color(white: dark ? 0.12 : 0.91))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.nsImage)
            #expect(image.size.width == 304)
            #expect(image.size.height >= 90 && image.size.height < 110)
            if let directory = ProcessInfo.processInfo.environment["KUMORO_POLISH_PREVIEW"],
               let data = image.tiffRepresentation, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(dark ? "dark.png" : "light.png"))
            }
        }
    }
}
