import AppKit

enum Markdown {
    /// indent, marker, gap, optional checkbox
    static let listItem = try! NSRegularExpression(
        pattern: #"^([ \t]*)([-*+•]|\d{1,9}[.)])([ \t]+)(\[[ xX]\](?:[ \t]+|$))?"#
    )
    static let heading = try! NSRegularExpression(pattern: #"^(#{1,6})[ \t]+\S"#)
    static let quote = try! NSRegularExpression(pattern: #"^[ \t]*>"#)
    static let inlineCode = try! NSRegularExpression(pattern: #"`[^`\n]+`"#)
    static let links = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    static let allowedLinkSchemes: Set<String> = ["http", "https", "mailto"]

    static func isAllowedLinkURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), allowedLinkSchemes.contains(scheme) else {
            return false
        }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return false }
        }
        return true
    }
}

/// Cached styling objects rebuilt only when `baseFontSize` or `monospaced` changes.
struct StyleCache {
    let fontSize: CGFloat
    let monospaced: Bool
    let bodyFont: NSFont
    let paragraphStyle: NSParagraphStyle
    let baseAttributes: [NSAttributedString.Key: Any]
    let headingFonts: [NSFont]
    let headingAttributes: [[NSAttributedString.Key: Any]]
    let inlineCodeFont: NSFont
    let inlineCodeAttributes: [NSAttributedString.Key: Any]
    let checkedAttributes: [NSAttributedString.Key: Any]

    static func make(fontSize: CGFloat, monospaced: Bool) -> StyleCache {
        func makeFont(size: CGFloat, weight: NSFont.Weight = .regular, mono: Bool = monospaced) -> NSFont {
            mono
                ? .monospacedSystemFont(ofSize: size, weight: weight)
                : .systemFont(ofSize: size, weight: weight)
        }

        let bodyFont = makeFont(size: fontSize)
        let mutableParagraph = NSMutableParagraphStyle()
        mutableParagraph.lineSpacing = round(fontSize * 0.28)
        mutableParagraph.paragraphSpacing = round(fontSize * 0.12)
        mutableParagraph.tabStops = []
        mutableParagraph.defaultTabInterval = fontSize * 1.7
        let paragraphStyle = (mutableParagraph.copy() as? NSParagraphStyle) ?? mutableParagraph

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle,
        ]

        let headingFonts: [NSFont] = (1...6).map { level in
            let size = fontSize + CGFloat(max(0, 4 - level)) * 1.5
            return makeFont(size: size, weight: .semibold)
        }
        let headingAttributes: [[NSAttributedString.Key: Any]] = headingFonts.map { [.font: $0] }

        let inlineCodeFont = makeFont(size: fontSize * 0.92, mono: true)
        let inlineCodeAttributes: [NSAttributedString.Key: Any] = [
            .font: inlineCodeFont,
            .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.12),
        ]

        let checkedAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: ThemeColors.completedTaskTextNSColor,
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        ]

        return StyleCache(
            fontSize: fontSize,
            monospaced: monospaced,
            bodyFont: bodyFont,
            paragraphStyle: paragraphStyle,
            baseAttributes: baseAttributes,
            headingFonts: headingFonts,
            headingAttributes: headingAttributes,
            inlineCodeFont: inlineCodeFont,
            inlineCodeAttributes: inlineCodeAttributes,
            checkedAttributes: checkedAttributes
        )
    }

    func headingFont(forLevel level: Int) -> NSFont {
        headingFonts[min(max(level, 1), headingFonts.count) - 1]
    }
}

/// Plain-text editor with smart list handling and light Markdown styling.
/// The file on disk always stays plain Markdown; styling is display-only.
final class SmartTextView: NSTextView, NSTextStorageDelegate {
    static weak var active: SmartTextView?

    var onEscape: (() -> Void)?
    var baseFontSize: CGFloat = 14
    var monospaced = false
    private var checkboxAccessibilityElements: [CheckboxAccessibilityElement] = []
    private var pendingCheckboxRange: NSRange?

    private(set) var styleCache: StyleCache?
    private(set) var restyleCount = 0

    var linkDetectionDebounceInterval: TimeInterval = 0.15
    private(set) var linkDetectionGeneration: UInt64 = 0
    private let linkDetectionQueue = DispatchQueue(label: "io.github.menunotes.link-detection", qos: .userInitiated)
    private var pendingLinkRange: NSRange?
    private var linkDetectionDebounceWorkItem: DispatchWorkItem?
    var linkScanner: ((String) -> [(NSRange, URL)])?
    var onLinkDetectionResult: ((_ generation: UInt64, _ applied: Bool) -> Void)?

    deinit {
        linkDetectionDebounceWorkItem?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: Setup

    func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        drawsBackground = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        smartInsertDeleteEnabled = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        textContainerInset = NSSize(width: 12, height: 12)
        textContainer?.lineFragmentPadding = 4
        insertionPointColor = .controlAccentColor
        linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        ensureStyleCache()
        textStorage?.delegate = self
        setAccessibilityHelp("Press Control-Tab or Control-Shift-Tab to move focus out of the editor to header controls.")
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsDidChange(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pendingCheckboxRange = nil
        if window != nil { SmartTextView.active = self }
    }

    override func resignFirstResponder() -> Bool {
        pendingCheckboxRange = nil
        return super.resignFirstResponder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    @objc private func accessibilityDisplayOptionsDidChange(_ notification: Notification) {
        applyAppearance()
    }

    func focus() {
        window?.makeFirstResponder(self)
    }

    func applyAppearance() {
        let styles = ensureStyleCache()
        typingAttributes = styles.baseAttributes
        invalidateLinkDetection()
        defer { needsDisplay = true }
        guard let storage = textStorage, storage.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        restyle(storage, range: fullRange)
        storage.endEditing()
        scheduleLinkDetection(for: fullRange)
    }

    func invalidateLinkDetection() {
        linkDetectionDebounceWorkItem?.cancel()
        linkDetectionDebounceWorkItem = nil
        pendingLinkRange = nil
        linkDetectionGeneration &+= 1
    }

    // MARK: Styling

    @discardableResult
    private func ensureStyleCache() -> StyleCache {
        if let cache = styleCache,
           cache.fontSize == baseFontSize,
           cache.monospaced == monospaced {
            return cache
        }
        let cache = StyleCache.make(fontSize: baseFontSize, monospaced: monospaced)
        styleCache = cache
        return cache
    }

    func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange, changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        pendingCheckboxRange = nil
        let range = (textStorage.string as NSString).paragraphRange(for: editedRange)
        restyle(textStorage, range: range)
        scheduleLinkDetection(for: range, editedRange: editedRange, delta: delta)
    }

    private func restyle(_ storage: NSTextStorage, range: NSRange) {
        defer { refreshCheckboxAccessibilityElements() }
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
        restyleCount += 1
        let styles = ensureStyleCache()
        let text = storage.string as NSString
        storage.setAttributes(styles.baseAttributes, range: range)

        text.enumerateSubstrings(in: range, options: [.byParagraphs]) { line, lineRange, _, _ in
            guard let line else { return }
            let ns = line as NSString
            let all = NSRange(location: 0, length: ns.length)
            func abs(_ r: NSRange) -> NSRange { NSRange(location: lineRange.location + r.location, length: r.length) }

            if let m = Markdown.heading.firstMatch(in: line, range: all) {
                let level = m.range(at: 1).length
                storage.addAttribute(.font, value: styles.headingFont(forLevel: level), range: lineRange)
                storage.addAttribute(.foregroundColor, value: ThemeColors.headingMarkerNSColor, range: abs(m.range(at: 1)))
            } else if let m = Markdown.listItem.firstMatch(in: line, range: all) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: abs(m.range(at: 2)))
                let box = m.range(at: 4)
                if box.location != NSNotFound {
                    let boxRange = abs(NSRange(location: box.location, length: 3))
                    let checked = ns.substring(with: NSRange(location: box.location + 1, length: 1)) != " "
                    storage.addAttribute(.foregroundColor,
                                         value: checked ? ThemeColors.checkedCheckboxNSColor : NSColor.controlAccentColor,
                                         range: boxRange)
                    let contentStart = NSMaxRange(m.range)
                    if checked, contentStart < ns.length {
                        let content = abs(NSRange(location: contentStart, length: ns.length - contentStart))
                        storage.addAttributes(styles.checkedAttributes, range: content)
                    }
                }
            } else if Markdown.quote.firstMatch(in: line, range: all) != nil {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
            }

            for m in Markdown.inlineCode.matches(in: line, range: all) {
                storage.addAttributes(styles.inlineCodeAttributes, range: abs(m.range))
            }
        }
    }

    private func scheduleLinkDetection(for range: NSRange, editedRange: NSRange? = nil, delta: Int = 0) {
        linkDetectionDebounceWorkItem?.cancel()
        linkDetectionDebounceWorkItem = nil
        linkDetectionGeneration &+= 1

        let storageLength = textStorage?.length ?? 0
        guard storageLength > 0 else {
            pendingLinkRange = nil
            return
        }

        var updatedPending: NSRange?
        if let existing = pendingLinkRange {
            if let editedRange {
                let oldEditEnd = editedRange.location + editedRange.length - delta
                var start = existing.location
                var end = NSMaxRange(existing)

                if start >= oldEditEnd {
                    start += delta
                } else if start > editedRange.location {
                    start = editedRange.location
                }

                if end >= oldEditEnd {
                    end += delta
                } else if end > editedRange.location {
                    end = NSMaxRange(editedRange)
                }

                let clampedStart = min(max(0, start), storageLength)
                let clampedEnd = min(max(clampedStart, end), storageLength)
                if clampedEnd > clampedStart {
                    updatedPending = NSRange(location: clampedStart, length: clampedEnd - clampedStart)
                }
            } else {
                let clampedStart = min(max(0, existing.location), storageLength)
                let clampedEnd = min(max(clampedStart, NSMaxRange(existing)), storageLength)
                if clampedEnd > clampedStart {
                    updatedPending = NSRange(location: clampedStart, length: clampedEnd - clampedStart)
                }
            }
        }

        let clampedStart = min(max(0, range.location), storageLength)
        let clampedEnd = min(max(clampedStart, NSMaxRange(range)), storageLength)
        let clampedRange = NSRange(location: clampedStart, length: clampedEnd - clampedStart)

        if let existing = updatedPending, clampedRange.length > 0 {
            pendingLinkRange = NSUnionRange(existing, clampedRange)
        } else if clampedRange.length > 0 {
            pendingLinkRange = clampedRange
        } else {
            pendingLinkRange = updatedPending
        }

        guard let targetRange = pendingLinkRange, targetRange.length > 0 else {
            pendingLinkRange = nil
            return
        }

        let generation = linkDetectionGeneration
        let workItem = DispatchWorkItem { [weak self] in
            self?.startLinkDetectionScan(for: generation)
        }
        linkDetectionDebounceWorkItem = workItem

        if linkDetectionDebounceInterval > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + linkDetectionDebounceInterval, execute: workItem)
        } else {
            DispatchQueue.main.async(execute: workItem)
        }
    }

    private func startLinkDetectionScan(for generation: UInt64) {
        guard generation == linkDetectionGeneration else { return }
        linkDetectionDebounceWorkItem = nil
        guard let storage = textStorage, let pending = pendingLinkRange else { return }

        let storageLength = storage.length
        let start = min(max(0, pending.location), storageLength)
        let end = min(max(start, NSMaxRange(pending)), storageLength)
        guard end > start else {
            pendingLinkRange = nil
            return
        }

        let scanRange = NSRange(location: start, length: end - start)
        let slice = (storage.string as NSString).substring(with: scanRange)
        let customScanner = linkScanner

        linkDetectionQueue.async { [weak self] in
            let matches: [(NSRange, URL)]
            if let customScanner {
                matches = customScanner(slice).map { (localRange, url) in
                    (NSRange(location: scanRange.location + localRange.location, length: localRange.length), url)
                }
            } else {
                var detected: [(NSRange, URL)] = []
                let sliceRange = NSRange(location: 0, length: (slice as NSString).length)
                Markdown.links.enumerateMatches(in: slice, range: sliceRange) { result, _, _ in
                    guard let result, let url = result.url, Markdown.isAllowedLinkURL(url) else { return }
                    let absRange = NSRange(location: scanRange.location + result.range.location, length: result.range.length)
                    detected.append((absRange, url))
                }
                matches = detected
            }

            DispatchQueue.main.async { [weak self] in
                self?.applyDetectedLinks(matches, for: generation)
            }
        }
    }

    private func applyDetectedLinks(_ matches: [(NSRange, URL)], for generation: UInt64) {
        guard generation == linkDetectionGeneration else {
            onLinkDetectionResult?(generation, false)
            return
        }
        pendingLinkRange = nil
        guard let storage = textStorage else {
            onLinkDetectionResult?(generation, false)
            return
        }

        if !matches.isEmpty {
            let length = storage.length
            storage.beginEditing()
            for (range, url) in matches where range.location >= 0 && NSMaxRange(range) <= length && Markdown.isAllowedLinkURL(url) {
                storage.addAttribute(.link, value: url, range: range)
            }
            storage.endEditing()
        }
        onLinkDetectionResult?(generation, true)
    }

    // MARK: Smart editing

    /// Range of the line containing `location`, without the line break.
    private func lineRange(at location: Int) -> NSRange {
        let ns = string as NSString
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }

    private func listMatch(in line: String) -> NSTextCheckingResult? {
        Markdown.listItem.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length))
    }

    @discardableResult
    private func replace(_ range: NSRange, with replacement: String) -> Bool {
        guard shouldChangeText(in: range, replacementString: replacement) else { return false }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        return true
    }

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length == 0 else { return super.insertNewline(sender) }

        let lr = lineRange(at: sel.location)
        let line = (string as NSString).substring(with: lr)
        let cursor = sel.location - lr.location

        if let m = listMatch(in: line), cursor >= m.range.length {
            let l = line as NSString
            let content = l.substring(from: m.range.length).trimmingCharacters(in: .whitespaces)
            if content.isEmpty {
                // Return on an empty item: outdent if nested, otherwise end the list.
                if m.range(at: 1).length > 0 {
                    shiftLines(by: -1)
                } else {
                    replace(lr, with: "")
                    setSelectedRange(NSRange(location: lr.location, length: 0))
                }
                return
            }
            var marker = l.substring(with: m.range(at: 2))
            if let n = Int(marker.dropLast()), let delimiter = marker.last {
                marker = "\(n + 1)\(delimiter)"
            }
            let box = m.range(at: 4).location != NSNotFound ? "[ ] " : ""
            let next = l.substring(with: m.range(at: 1)) + marker + l.substring(with: m.range(at: 3)) + box
            insertText("\n" + next, replacementRange: sel)
            return
        }

        // Keep indentation on plain lines.
        let indent = String(line.prefix { $0 == " " || $0 == "\t" }.prefix(cursor))
        if indent.isEmpty {
            super.insertNewline(sender)
        } else {
            insertText("\n" + indent, replacementRange: sel)
        }
    }

    override func insertTab(_ sender: Any?) {
        let sel = selectedRange()
        let ns = string as NSString
        let multiLine = sel.length > 0 && ns.substring(with: sel).contains("\n")
        let onListItem = listMatch(in: ns.substring(with: lineRange(at: sel.location))) != nil
        if multiLine || onListItem {
            shiftLines(by: 1)
        } else {
            super.insertTab(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        shiftLines(by: -1)
    }

    /// Indent (+1) or outdent (-1) every line touched by the selection.
    private func shiftLines(by direction: Int) {
        let ns = string as NSString
        let sel = selectedRange()
        let block = ns.lineRange(for: sel)
        let original = ns.substring(with: block)
        let endsWithNewline = original.hasSuffix("\n")
        var lines = original.components(separatedBy: "\n")
        var firstDelta = 0

        for i in lines.indices {
            if endsWithNewline && i == lines.count - 1 { continue }
            var delta = 0
            if direction > 0 {
                lines[i] = "\t" + lines[i]
                delta = 1
            } else if lines[i].hasPrefix("\t") {
                lines[i].removeFirst()
                delta = -1
            } else {
                let spaces = min(4, lines[i].prefix { $0 == " " }.count)
                lines[i].removeFirst(spaces)
                delta = -spaces
            }
            if i == 0 { firstDelta = delta }
        }

        let updated = lines.joined(separator: "\n")
        guard updated != original else { return }
        replace(block, with: updated)

        if sel.length == 0 {
            setSelectedRange(NSRange(location: max(block.location, sel.location + firstDelta), length: 0))
        } else {
            let length = (updated as NSString).length - (endsWithNewline ? 1 : 0)
            setSelectedRange(NSRange(location: block.location, length: max(0, length)))
        }
    }

    /// Ticks/unticks a checkbox, or turns the line into a checkbox item.
    func toggleCheckbox(at location: Int) {
        let length = (string as NSString).length
        guard location >= 0, location <= length else { return }

        let sel = selectedRange()
        let lr = lineRange(at: location)
        let line = (string as NSString).substring(with: lr)
        let changed: Bool

        if let m = listMatch(in: line) {
            let box = m.range(at: 4)
            if box.location != NSNotFound {
                let mark = NSRange(location: lr.location + box.location + 1, length: 1)
                let checked = (string as NSString).substring(with: mark) != " "
                changed = replace(mark, with: checked ? " " : "x")
                if changed { setSelectedRange(sel) }
            } else {
                let at = lr.location + m.range.length
                changed = replace(NSRange(location: at, length: 0), with: "[ ] ")
                if changed {
                    setSelectedRange(NSRange(location: sel.location >= at ? sel.location + 4 : sel.location, length: 0))
                }
            }
        } else {
            let at = lr.location + line.prefix { $0 == " " || $0 == "\t" }.utf16.count
            changed = replace(NSRange(location: at, length: 0), with: "- [ ] ")
            if changed {
                setSelectedRange(NSRange(location: sel.location >= at ? sel.location + 6 : sel.location, length: 0))
            }
        }

        if changed {
            notifyCheckboxChange(atLineLocation: lr.location)
        }
    }

    private func checkboxRange(at index: Int) -> NSRange? {
        guard index <= (string as NSString).length else { return nil }
        let lr = lineRange(at: index)
        let line = (string as NSString).substring(with: lr)
        guard let m = listMatch(in: line), m.range(at: 4).location != NSNotFound else { return nil }
        let r = NSRange(location: lr.location + m.range(at: 4).location, length: 3)
        return (index >= r.location && index < NSMaxRange(r)) ? r : nil
    }

    // Typing "[]" + space at the start of a line makes a checkbox.
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if let s = insertString as? String, s == " ", replacementRange.location == NSNotFound {
            let sel = selectedRange()
            if sel.length == 0 {
                let lr = lineRange(at: sel.location)
                let before = (string as NSString).substring(with: NSRange(location: lr.location, length: sel.location - lr.location))
                if before.trimmingCharacters(in: .whitespaces) == "[]" {
                    let start = lr.location + (before as NSString).range(of: "[]").location
                    super.insertText("- [ ] ", replacementRange: NSRange(location: start, length: sel.location - start))
                    return
                }
            }
        }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    // MARK: Events

    override func mouseDown(with event: NSEvent) {
        pendingCheckboxRange = nil
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .command]).isEmpty {
            let point = convert(event.locationInWindow, from: nil)
            if bounds.contains(point) {
                let index = characterIndexForInsertion(at: point)
                if let box = checkboxRange(at: index),
                   let boxRect = viewRect(forCharacterRange: box),
                   boxRect.contains(point) {
                    pendingCheckboxRange = box
                    focus()
                    return
                }
            }
        }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let pendingRange = pendingCheckboxRange else {
            super.mouseUp(with: event)
            return
        }
        pendingCheckboxRange = nil

        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point),
              let boxRect = viewRect(forCharacterRange: pendingRange),
              boxRect.contains(point)
        else {
            return
        }

        let index = characterIndexForInsertion(at: point)
        if checkboxRange(at: index) == pendingRange {
            toggleCheckbox(at: pendingRange.location)
        }
    }

    override func keyDown(with event: NSEvent) {
        if handleFocusExit(with: event) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleFocusExit(with: event) { return true }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36, flags == .command, window?.firstResponder === self {
            toggleCheckbox(at: selectedRange().location)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleFocusExit(with event: NSEvent) -> Bool {
        guard event.keyCode == 48, window?.firstResponder === self else { return false }
        let modifiers = event.modifierFlags.intersection([.control, .shift, .option, .command])
        if modifiers == .control {
            window?.selectNextKeyView(self)
            return true
        }
        if modifiers == [.control, .shift] {
            window?.selectPreviousKeyView(self)
            return true
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        let existing = super.accessibilityChildren() ?? []
        return existing + checkboxAccessibilityElements
    }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        if let window {
            let visibleInScreen = window.convertToScreen(convert(visibleRect, to: nil))
            if visibleInScreen.contains(point),
               let match = checkboxAccessibilityElements.first(where: { $0.accessibilityFrame().contains(point) }) {
                return match
            }
        }
        return super.accessibilityHitTest(point)
    }

    func refreshCheckboxAccessibilityElements(resetExisting: Bool = false) {
        let previous = checkboxAccessibilityElements
        var reusableByRange: [NSRange: CheckboxAccessibilityElement] = [:]
        if !resetExisting {
            for element in previous {
                reusableByRange[element.boxRange] = element
            }
        }

        let text = string as NSString
        let fullRange = NSRange(location: 0, length: text.length)
        var updated: [CheckboxAccessibilityElement] = []

        text.enumerateSubstrings(in: fullRange, options: [.byParagraphs]) { line, lineRange, _, _ in
            guard let line else { return }
            let ns = line as NSString
            let all = NSRange(location: 0, length: ns.length)
            guard let m = Markdown.listItem.firstMatch(in: line, range: all) else { return }
            let box = m.range(at: 4)
            guard box.location != NSNotFound else { return }

            let boxRange = NSRange(location: lineRange.location + box.location, length: 3)
            let checked = ns.substring(with: NSRange(location: box.location + 1, length: 1)) != " "
            let contentStart = NSMaxRange(m.range)
            let rawLabel = contentStart < ns.length ? ns.substring(from: contentStart) : ""
            let trimmed = rawLabel.trimmingCharacters(in: .whitespaces)
            let taskLabel = trimmed.isEmpty ? "Task" : trimmed

            if let existing = reusableByRange[boxRange] {
                existing.lineLocation = lineRange.location
                existing.taskLabel = taskLabel
                existing.isChecked = checked
                updated.append(existing)
            } else {
                updated.append(CheckboxAccessibilityElement(
                    parent: self,
                    boxRange: boxRange,
                    lineLocation: lineRange.location,
                    taskLabel: taskLabel,
                    isChecked: checked
                ))
            }
        }

        let structureChanged = previous.count != updated.count ||
            zip(previous, updated).contains { $0 !== $1 }
        checkboxAccessibilityElements = updated

        if structureChanged {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                NSAccessibility.post(element: self, notification: .layoutChanged)
            }
        }
    }

    func viewRect(forCharacterRange charRange: NSRange) -> NSRect? {
        guard let layoutManager,
              let textContainer,
              charRange.location != NSNotFound,
              charRange.location >= 0,
              NSMaxRange(charRange) <= (string as NSString).length
        else {
            return nil
        }
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    func screenRect(forCharacterRange charRange: NSRange) -> NSRect {
        guard let window, let rect = viewRect(forCharacterRange: charRange) else {
            return .zero
        }
        let rectInWindow = convert(rect, to: nil)
        return window.convertToScreen(rectInWindow)
    }

    private func notifyCheckboxChange(atLineLocation lineLocation: Int) {
        guard let element = checkboxAccessibilityElements.first(where: { $0.lineLocation == lineLocation }) else {
            return
        }
        NSAccessibility.post(element: element, notification: .valueChanged)
        let state = element.isChecked ? "checked" : "unchecked"
        postAccessibilityAnnouncement("\(element.taskLabel), \(state)")
    }

    private func postAccessibilityAnnouncement(_ message: String) {
        NSAccessibility.post(
            element: window ?? NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}

/// Virtual accessibility element exposing an inline Markdown task checkbox to VoiceOver.
private final class CheckboxAccessibilityElement: NSAccessibilityElement {
    weak var textView: SmartTextView?
    var boxRange: NSRange
    var lineLocation: Int
    var taskLabel: String
    var isChecked: Bool

    init(
        parent: SmartTextView,
        boxRange: NSRange,
        lineLocation: Int,
        taskLabel: String,
        isChecked: Bool
    ) {
        self.textView = parent
        self.boxRange = boxRange
        self.lineLocation = lineLocation
        self.taskLabel = taskLabel
        self.isChecked = isChecked
        super.init()
        setAccessibilityParent(parent)
        setAccessibilityRole(.checkBox)
        setAccessibilityElement(true)
        setAccessibilityEnabled(true)
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .checkBox
    }

    override func accessibilityParent() -> Any? {
        textView
    }

    override func accessibilityLabel() -> String? {
        taskLabel
    }

    override func accessibilityTitle() -> String? {
        taskLabel
    }

    override func accessibilityValue() -> Any? {
        NSNumber(value: isChecked ? 1 : 0)
    }

    override func accessibilityFrame() -> NSRect {
        guard let textView else { return .zero }
        return textView.screenRect(forCharacterRange: boxRange)
    }

    override func isAccessibilityEnabled() -> Bool {
        true
    }

    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityPerformPress() -> Bool {
        guard let textView else { return false }
        textView.toggleCheckbox(at: boxRange.location)
        return true
    }
}
