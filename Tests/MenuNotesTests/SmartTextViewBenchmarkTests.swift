import AppKit
import SwiftUI
import XCTest
@testable import MenuNotes

final class SmartTextViewBenchmarkTests: XCTestCase {
    private func makeLargeMarkdownNote(sections: Int = 100) -> String {
        var lines: [String] = []
        lines.reserveCapacity(sections * 6)
        for i in 1...sections {
            lines.append("# Section \(i): Architecture & Links")
            lines.append("- [x] Completed milestone \(i) with `inline_code_\(i)`")
            lines.append("- [ ] Review https://example.com/notes/\(i)?ref=menunotes and https://docs.swift.org/section-\(i)")
            lines.append("> Quoted commentary for section \(i) mentioning `NSLayoutManager`")
            lines.append("Plain paragraph \(i) referencing https://github.com/asaiatin/MenuNotes/issues/\(i)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Mirrors the pre-optimization implementation: per-call font/paragraph allocations
    /// and synchronous `Markdown.links.enumerateMatches` on the main thread.
    private func legacyRestyle(
        _ storage: NSTextStorage,
        range: NSRange,
        baseFontSize: CGFloat,
        monospaced: Bool
    ) {
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }

        func font(size: CGFloat? = nil, weight: NSFont.Weight = .regular, mono: Bool? = nil) -> NSFont {
            let s = size ?? baseFontSize
            return (mono ?? monospaced)
                ? .monospacedSystemFont(ofSize: s, weight: weight)
                : .systemFont(ofSize: s, weight: weight)
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = round(baseFontSize * 0.28)
        paragraph.paragraphSpacing = round(baseFontSize * 0.12)
        paragraph.tabStops = []
        paragraph.defaultTabInterval = baseFontSize * 1.7

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font(),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]

        let text = storage.string as NSString
        storage.setAttributes(baseAttributes, range: range)

        text.enumerateSubstrings(in: range, options: [.byParagraphs]) { line, lineRange, _, _ in
            guard let line else { return }
            let ns = line as NSString
            let all = NSRange(location: 0, length: ns.length)
            func abs(_ r: NSRange) -> NSRange { NSRange(location: lineRange.location + r.location, length: r.length) }

            if let m = Markdown.heading.firstMatch(in: line, range: all) {
                let level = m.range(at: 1).length
                let size = baseFontSize + CGFloat(max(0, 4 - level)) * 1.5
                storage.addAttribute(.font, value: font(size: size, weight: .semibold), range: lineRange)
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: abs(m.range(at: 1)))
            } else if let m = Markdown.listItem.firstMatch(in: line, range: all) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: abs(m.range(at: 2)))
                let box = m.range(at: 4)
                if box.location != NSNotFound {
                    let boxRange = abs(NSRange(location: box.location, length: 3))
                    let checked = ns.substring(with: NSRange(location: box.location + 1, length: 1)) != " "
                    storage.addAttribute(.foregroundColor,
                                         value: checked ? NSColor.tertiaryLabelColor : NSColor.controlAccentColor,
                                         range: boxRange)
                    let contentStart = NSMaxRange(m.range)
                    if checked, contentStart < ns.length {
                        let content = abs(NSRange(location: contentStart, length: ns.length - contentStart))
                        storage.addAttributes([
                            .foregroundColor: NSColor.tertiaryLabelColor,
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        ], range: content)
                    }
                }
            } else if Markdown.quote.firstMatch(in: line, range: all) != nil {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
            }

            for m in Markdown.inlineCode.matches(in: line, range: all) {
                storage.addAttributes([
                    .font: font(size: baseFontSize * 0.92, mono: true),
                    .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12),
                ], range: abs(m.range))
            }
        }

        Markdown.links.enumerateMatches(in: storage.string, range: range) { result, _, _ in
            guard let result, let url = result.url else { return }
            storage.addAttribute(.link, value: url, range: result.range)
        }
    }

    private func measureMainThreadMs(_ block: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        block()
        return (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    }

    func testBeforeAfterMainThreadBenchmark() throws {
        let largeNote = makeLargeMarkdownNote(sections: 100)

        // 1. Initial setup: Before (two full restyles + sync link detection) vs After (EditorView.makeScrollView)
        let beforeInitialMs = measureMainThreadMs {
            let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 480))
            tv.string = largeNote
            if let storage = tv.textStorage {
                let full = NSRange(location: 0, length: storage.length)
                // Mirrors tv.string = text (didProcessEditing) followed by unbatched tv.applyAppearance()
                legacyRestyle(storage, range: full, baseFontSize: 14, monospaced: false)
                legacyRestyle(storage, range: full, baseFontSize: 14, monospaced: false)
            }
        }

        var optimizedTV: SmartTextView!
        let afterInitialMs = measureMainThreadMs {
            let editor = EditorView(
                noteID: "bench",
                externalRevision: 0,
                fontSize: 14,
                monospaced: false,
                textForNote: { _ in largeNote },
                onTextChange: { _ in },
                onEscape: {}
            )
            let scroll = editor.makeScrollView(coordinator: editor.makeCoordinator())
            optimizedTV = scroll.documentView as? SmartTextView
        }
        let tv = try XCTUnwrap(optimizedTV)
        XCTAssertEqual(tv.restyleCount, 1)

        // 2. applyAppearance(): Before (unbatched + sync links) vs After (batched + cached + debounced links)
        let legacyTV = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 480))
        legacyTV.string = largeNote
        let legacyStorage = try XCTUnwrap(legacyTV.textStorage)
        let beforeAppearanceMs = measureMainThreadMs {
            legacyRestyle(legacyStorage, range: NSRange(location: 0, length: legacyStorage.length), baseFontSize: 16, monospaced: true)
        }

        tv.baseFontSize = 16
        tv.monospaced = true
        let afterAppearanceMs = measureMainThreadMs {
            tv.applyAppearance()
        }

        // 3. Rapid edits (40 edits across URL-bearing paragraphs)
        let editCount = 40
        let beforeRapidEditsMs = measureMainThreadMs {
            for i in 0..<editCount {
                let loc = min(i * 120, legacyStorage.length)
                legacyStorage.replaceCharacters(in: NSRange(location: loc, length: 0), with: "a")
                let para = (legacyStorage.string as NSString).paragraphRange(for: NSRange(location: loc, length: 1))
                legacyRestyle(legacyStorage, range: para, baseFontSize: 16, monospaced: true)
            }
        }

        let optimizedStorage = try XCTUnwrap(tv.textStorage)
        let afterRapidEditsMs = measureMainThreadMs {
            for i in 0..<editCount {
                let loc = min(i * 120, optimizedStorage.length)
                optimizedStorage.replaceCharacters(in: NSRange(location: loc, length: 0), with: "a")
            }
        }

        print(String(
            format: """
            MenuNotes Main-Thread Benchmark (100 sections):
              Initial setup:   before=%.2f ms  after=%.2f ms
              applyAppearance: before=%.2f ms  after=%.2f ms
              Rapid %d edits:  before=%.2f ms  after=%.2f ms
            """,
            beforeInitialMs, afterInitialMs,
            beforeAppearanceMs, afterAppearanceMs,
            editCount, beforeRapidEditsMs, afterRapidEditsMs
        ))

        XCTAssertLessThan(afterInitialMs, beforeInitialMs, "Optimized initial setup should reduce main-thread time")
        XCTAssertLessThan(afterAppearanceMs, beforeAppearanceMs, "Optimized applyAppearance() should reduce main-thread time")
        XCTAssertLessThan(afterRapidEditsMs, beforeRapidEditsMs, "Optimized rapid edits should reduce main-thread time")
    }

    func testPerformanceApplyAppearance() {
        let largeNote = makeLargeMarkdownNote(sections: 100)
        let editor = EditorView(
            noteID: "perf-appearance",
            externalRevision: 0,
            fontSize: 14,
            monospaced: false,
            textForNote: { _ in largeNote },
            onTextChange: { _ in },
            onEscape: {}
        )
        let scroll = editor.makeScrollView(coordinator: editor.makeCoordinator())
        guard let tv = scroll.documentView as? SmartTextView else {
            XCTFail("Expected SmartTextView")
            return
        }

        measure {
            tv.applyAppearance()
        }
    }

    func testPerformanceRapidEdits() {
        let largeNote = makeLargeMarkdownNote(sections: 100)
        let editor = EditorView(
            noteID: "perf-edits",
            externalRevision: 0,
            fontSize: 14,
            monospaced: false,
            textForNote: { _ in largeNote },
            onTextChange: { _ in },
            onEscape: {}
        )
        let scroll = editor.makeScrollView(coordinator: editor.makeCoordinator())
        guard let tv = scroll.documentView as? SmartTextView,
              let storage = tv.textStorage else {
            XCTFail("Expected SmartTextView with textStorage")
            return
        }

        measure {
            for i in 0..<30 {
                let loc = min(i * 100, storage.length)
                storage.replaceCharacters(in: NSRange(location: loc, length: 0), with: "x")
            }
        }
    }
}
