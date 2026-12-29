import XCTest
import AppKit
import CoreImage
@testable import SwiftTerm
@testable import ResearchDesk

final class PaperScreenTests: XCTestCase {
    func testWhitesAreDimmedAndAllColorsMapToWarmInk() throws {
        let tone = PaperTone()
        let white = tone.map(red: 1, green: 1, blue: 1)
        XCTAssertLessThan(white.x, 0.85)
        XCTAssertGreaterThan(white.x, white.y)
        XCTAssertGreaterThan(white.y, white.z)
        XCTAssertEqual(tone.map(red: 0, green: 0, blue: 0), tone.ink)
        XCTAssertEqual(tone.map(red: 0, green: 0, blue: 0, alpha: 0), .zero)
        XCTAssertLessThan(PaperTone(dimming: 1).white.x, PaperTone(dimming: 0).white.x)
        XCTAssertLessThan(PaperTone(warmth: 1).white.z, PaperTone(warmth: 0).white.z)
    }

    func testActualFilterCapsWhiteAndPreservesTransparency() throws {
        let context = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
        let filter = PaperTone().filter()
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        filter.setValue(white, forKey: kCIInputImageKey)
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(try XCTUnwrap(filter.outputImage), toBitmap: &pixel, rowBytes: 4,
                       bounds: white.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertLessThan(pixel[0], 220)
        XCTAssertGreaterThan(pixel[0], pixel[1])
        XCTAssertGreaterThan(pixel[1], pixel[2])
        XCTAssertEqual(pixel[3], 255)
        XCTAssertEqual(Double(pixel[0]), PaperTone().white.x * 255, accuracy: 3)
        filter.setValue(CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: white.extent), forKey: kCIInputImageKey)
        context.render(try XCTUnwrap(filter.outputImage), toBitmap: &pixel, rowBytes: 4,
                       bounds: white.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertLessThan(pixel[0], 24)
        filter.setValue(CIImage(color: .clear).cropped(to: white.extent), forKey: kCIInputImageKey)
        context.render(try XCTUnwrap(filter.outputImage), toBitmap: &pixel, rowBytes: 4,
                       bounds: white.extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertEqual(pixel, [0, 0, 0, 0])
    }

    func testWhiteToRedRangeRemovesBlueAndGreenIncludingFromInk() throws {
        var previousBlue = 1.0
        for index in 0...100 {
            let tone = PaperTone(warmth: Double(index) / 100)
            XCTAssertLessThanOrEqual(tone.white.z, previousBlue + 0.00001)
            XCTAssertGreaterThan(tone.white.x, tone.ink.x)
            XCTAssertGreaterThanOrEqual(tone.white.y, tone.ink.y)
            XCTAssertGreaterThanOrEqual(tone.white.z, tone.ink.z)
            previousBlue = tone.white.z
        }
        let neutral = PaperTone(warmth: 0)
        XCTAssertEqual(neutral.white.x, neutral.white.y)
        XCTAssertEqual(neutral.white.y, neutral.white.z)
        let red = PaperTone(warmth: 1)
        for level in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let pixel = red.map(red: level, green: level, blue: level)
            XCTAssertEqual(pixel.y, 0)
            XCTAssertEqual(pixel.z, 0)
        }
        let context = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
        let filter = red.filter()
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        filter.setValue(CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: bounds), forKey: kCIInputImageKey)
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(try XCTUnwrap(filter.outputImage), toBitmap: &pixel, rowBytes: 4, bounds: bounds, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertGreaterThan(pixel[0], 150)
        XCTAssertEqual(pixel[1], 0)
        XCTAssertEqual(pixel[2], 0)
        XCTAssertLessThan(PaperTone(brightness: 0.3).white.x, PaperTone(brightness: 1).white.x)
    }

    @MainActor func testTerminalPaletteRestoresSessionColorsWithoutClearingContents() {
        let terminal = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        let originalForeground = NSColor(red: 0.7, green: 0.8, blue: 0.9, alpha: 1)
        let originalBackground = NSColor(white: 0.17, alpha: 1)
        terminal.nativeForegroundColor = originalForeground
        terminal.nativeBackgroundColor = originalBackground
        terminal.feed(text: "existing shell output")
        let palette = PaperTerminalPalette()
        palette.apply(to: terminal, paper: true)
        XCTAssertTrue(terminal.inkOnPaper)
        let prompt = Attribute(fg: .ansi256(code: 10), bg: .defaultColor, style: .none)
        let inverse = Attribute(fg: .trueColor(red: 0, green: 255, blue: 0), bg: .defaultColor, style: .inverse)
        let promptAttributes = terminal.getAttributes(prompt, withUrl: false)
        XCTAssertEqual(promptAttributes?[.foregroundColor] as? NSColor, terminal.nativeForegroundColor)
        XCTAssertEqual(promptAttributes?[.backgroundColor] as? NSColor, terminal.nativeBackgroundColor)
        let inverseAttributes = terminal.getAttributes(inverse, withUrl: false)
        XCTAssertEqual(inverseAttributes?[.foregroundColor] as? NSColor, terminal.nativeBackgroundColor)
        XCTAssertEqual(inverseAttributes?[.backgroundColor] as? NSColor, terminal.nativeForegroundColor)
        XCTAssertEqual(terminal.nativeBackgroundColor, NSColor(white: 0.91, alpha: 1))
        palette.apply(to: terminal, paper: true)
        palette.apply(to: terminal, paper: false)
        XCTAssertFalse(terminal.inkOnPaper)
        XCTAssertNotEqual(terminal.getAttributes(prompt, withUrl: false)?[.foregroundColor] as? NSColor, originalForeground)
        XCTAssertEqual(terminal.nativeForegroundColor, originalForeground)
        XCTAssertEqual(terminal.nativeBackgroundColor, originalBackground)
        XCTAssertTrue(terminal.getTerminal().getLine(row: 0)?.translateToString().contains("existing shell output") == true)
    }
}

final class PaperDayScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }
    private func date(_ hour: Int, _ minute: Int, day: Int = 29, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    func testScheduleHandlesOvernightAndGradualTransitions() {
        let schedule = PaperDaySchedule()
        XCTAssertEqual(schedule.temperature(at: date(6, 59), calendar: calendar), 1)
        XCTAssertEqual(schedule.temperature(at: date(7, 0), calendar: calendar), 1)
        XCTAssertEqual(schedule.temperature(at: date(7, 15), calendar: calendar), 0.59, accuracy: 0.0001)
        XCTAssertEqual(schedule.temperature(at: date(7, 30), calendar: calendar), 0.18, accuracy: 0.0001)
        XCTAssertEqual(schedule.temperature(at: date(18, 15), calendar: calendar), 0.39, accuracy: 0.0001)
        XCTAssertEqual(schedule.temperature(at: date(22, 30), calendar: calendar), 1)
        XCTAssertEqual(schedule.temperature(at: date(0, 0), calendar: calendar), 1)
    }
    func testScheduleUsesLocalClockOnDSTDaysAndSupportsNightShifts() {
        let schedule = PaperDaySchedule()
        XCTAssertEqual(schedule.temperature(at: date(8, 0, day: 29, month: 3), calendar: calendar), 0.18, accuracy: 0.0001)
        XCTAssertEqual(schedule.temperature(at: date(8, 0, day: 25, month: 10), calendar: calendar), 0.18, accuracy: 0.0001)
        let nightShift = PaperDaySchedule(day: 20 * 60, evening: 5 * 60, night: 9 * 60)
        XCTAssertEqual(nightShift.temperature(at: date(0, 0), calendar: calendar), 0.18, accuracy: 0.0001)
        XCTAssertEqual(nightShift.temperature(at: date(6, 0), calendar: calendar), 0.6, accuracy: 0.0001)
        XCTAssertEqual(nightShift.temperature(at: date(10, 0), calendar: calendar), 1)
    }
    func testInvalidTimesRetainManualColor() {
        XCTAssertFalse(PaperDaySchedule(day: 60, evening: 60).isValid)
        XCTAssertEqual(PaperDaySchedule(day: 60, evening: 60).temperature(at: date(12, 0), fallback: 0.42), 0.42)
        XCTAssertFalse(PaperDaySchedule(day: -1).isValid)
    }
}
