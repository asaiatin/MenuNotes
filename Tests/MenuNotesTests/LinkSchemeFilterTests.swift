import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import MenuNotes

final class LinkSchemeFilterTests: XCTestCase {
    func testAllowedLinkURLSchemesPass() throws {
        let allowed = [
            "http://example.com",
            "https://example.com/path?query=1#frag",
            "HTTP://example.com",
            "HTTPS://Example.COM/docs",
            "mailto:user@example.com",
            "MAILTO:User@Example.COM?subject=Hello",
        ]

        for raw in allowed {
            let url = try XCTUnwrap(URL(string: raw), "Expected valid URL for \(raw)")
            XCTAssertTrue(Markdown.isAllowedLinkURL(url), "Expected \(raw) to be allowed")
        }
    }

    func testDisallowedLinkURLSchemesAreRejected() throws {
        let disallowed = [
            "file:///etc/passwd",
            "FILE:///Applications/Calculator.app",
            "smb://server.local/share",
            "ssh://user@host.example.com",
            "javascript:alert(1)",
            "shortcuts://run-shortcut?name=Test",
            "ftp://example.com/file.txt",
            "data:text/html,<script>alert(1)</script>",
            "tel:+15551234567",
            "http://",
            "https://",
            "https:///path-without-host",
            "http:",
            "https:",
            "example.com/no-scheme",
            "/etc/passwd",
        ]

        for raw in disallowed {
            if let url = URL(string: raw) {
                XCTAssertFalse(Markdown.isAllowedLinkURL(url), "Expected \(raw) to be rejected")
            }
        }
    }

    @MainActor
    func testSmartTextViewOnlyAttachesLinkAttributesForAllowedSchemes() throws {
        let textView = SmartTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        textView.configure()
        textView.linkDetectionDebounceInterval = 0.01
        textView.string = [
            "https://example.com",
            "http://example.org",
            "mailto:user@example.com",
            "file:///etc/passwd",
            "smb://server.local/share",
            "ssh://host.local",
            "shortcuts://run-shortcut?name=Demo",
        ].joined(separator: "\n")

        let linksApplied = expectation(description: "Debounced link detection applied")
        textView.onLinkDetectionResult = { _, applied in
            if applied { linksApplied.fulfill() }
        }
        textView.applyAppearance()
        wait(for: [linksApplied], timeout: 2.0)
        textView.onLinkDetectionResult = nil

        let storage = try XCTUnwrap(textView.textStorage)
        let nsText = textView.string as NSString

        for allowed in ["https://example.com", "http://example.org", "mailto:user@example.com"] {
            let range = nsText.range(of: allowed)
            XCTAssertNotEqual(range.location, NSNotFound)
            var foundLink: URL?
            storage.enumerateAttribute(.link, in: range) { value, _, stop in
                if let url = value as? URL {
                    foundLink = url
                    stop.pointee = true
                }
            }
            XCTAssertNotNil(foundLink, "Expected .link attribute for \(allowed)")
        }

        for disallowed in [
            "file:///etc/passwd",
            "smb://server.local/share",
            "ssh://host.local",
            "shortcuts://run-shortcut?name=Demo",
        ] {
            let range = nsText.range(of: disallowed)
            XCTAssertNotEqual(range.location, NSNotFound)
            storage.enumerateAttribute(.link, in: range) { value, _, _ in
                XCTAssertNil(value, "Expected no .link attribute for \(disallowed)")
            }
        }
    }

    @MainActor
    func testCoordinatorClickedOnLinkEnforcesAllowlistAndAlwaysReturnsTrue() throws {
        var openedURLs: [URL] = []
        let editor = EditorView(
            noteID: "note-1",
            externalRevision: 0,
            fontSize: 14,
            monospaced: false,
            textForNote: { _ in "" },
            onTextChange: { _ in },
            onEscape: {}
        )
        let coordinator = editor.makeCoordinator()
        coordinator.openURL = { openedURLs.append($0) }
        let textView = NSTextView()

        let httpsURL = try XCTUnwrap(URL(string: "HTTPS://example.com/page"))
        let mailtoString = "mailto:test@example.com"
        let fileURL = try XCTUnwrap(URL(string: "file:///etc/passwd"))
        let shortcutsString = "shortcuts://run-shortcut?name=Exploit"

        XCTAssertTrue(coordinator.textView(textView, clickedOnLink: httpsURL, at: 0))
        XCTAssertTrue(coordinator.textView(textView, clickedOnLink: mailtoString, at: 0))
        XCTAssertTrue(coordinator.textView(textView, clickedOnLink: fileURL, at: 0))
        XCTAssertTrue(coordinator.textView(textView, clickedOnLink: shortcutsString, at: 0))
        XCTAssertTrue(coordinator.textView(textView, clickedOnLink: 42, at: 0))

        XCTAssertEqual(openedURLs.map(\.absoluteString), [
            "HTTPS://example.com/page",
            "mailto:test@example.com",
        ])
    }
}
