import AppKit
import Foundation
import OMSCore
import OMSDesign
import OMSOCR
import OSLog
import UniformTypeIdentifiers

/// Text and image publication share the same success contract in the OCR panel and translation lens.
protocol OCRPasteboard: AnyObject {
    func writeOCRItem(_ item: NSPasteboardItem) -> Bool
    func writeOCRImage(_ image: CGImage, png: Data) -> Bool
}

extension NSPasteboard: OCRPasteboard {
    func writeOCRItem(_ item: NSPasteboardItem) -> Bool {
        clearContents()
        return writeObjects([item])
    }

    func writeOCRImage(_ image: CGImage, png: Data) -> Bool {
        PasteboardWriter.write(png: png, image: image, to: self)
    }
}

extension TextRecognitionModel {
    /// Rendered translated overlay image when showing an image translation.
    var translatedImage: CGImage? {
        translates ? translation?.image : nil
    }

    var canPinImage: Bool {
        TextRecognitionWindowController.onPinImage != nil
    }

    func copyTranslatedImage() {
        guard let image = translatedImage,
              let png = try? ImageExporter.encoded(image, as: .png, pixelsPerPoint: Double(scale)),
              pasteboard.writeOCRImage(image, png: png) else {
            copyFailed(String(localized: "Couldn’t copy the translated image.", bundle: .module))
            return
        }
        flashCopied(String(localized: "Translated image copied", bundle: .module))
    }

    func saveTranslatedImage() {
        guard let image = translatedImage else { return }
        let scale = scale
        let directory = settings.exportDirectory
        Task { [weak self] in
            let url = await SavePanel.ask(
                name: String(localized: "Translated Image", bundle: .module),
                types: [.png, .jpeg, .heic],
                directory: directory
            )
            guard let url else { return }
            let format = ImageExporter.Format(fileExtension: url.pathExtension) ?? .png
            do {
                try await ImageExporter.write(image, to: url, format: format, pixelsPerPoint: Double(scale))
                self?.announce(String(localized: "Translated image saved", bundle: .module))
            } catch {
                Log.capture.error("Could not save the translated image: \(error.localizedDescription, privacy: .public)")
                self?.showNotice(String(localized: "Couldn’t save the translated image.", bundle: .module))
            }
        }
    }

    func pinTranslatedImage() {
        guard let image = translatedImage, let pin = TextRecognitionWindowController.onPinImage else { return }
        pin(image, scale)
    }

    /// Formats a LaTeX formula with the configured `formulaDelimiter` and copies it to the clipboard.
    /// The row that asked shows the copy; the toolbar's Copy stays for the whole text.
    /// - Returns: whether anything was copied.
    @discardableResult
    func copyFormula(_ latex: String) -> Bool {
        let wrapped = formulaDelimiter().wrap(latex)
        guard !wrapped.isEmpty else { return false }
        guard write({ $0.setString(wrapped, forType: .string) }) else { return false }
        announce(String(localized: "Copied", bundle: .module))
        return true
    }

    /// - Returns: whether anything was copied.
    @discardableResult
    func copyFormulaAsMathML(_ latex: String) -> Bool {
        guard let markup = FormulaMathML.convert(latex) else {
            showNotice(String(localized: "This formula can’t be converted to MathML. You can still copy it as LaTeX.", bundle: .module))
            return false
        }
        guard write({ item in
            if let type = UTType(mimeType: "application/mathml+xml"),
               !item.setString(markup, forType: NSPasteboard.PasteboardType(type.identifier)) { return false }
            return item.setString(markup, forType: .string)
        }) else { return false }
        announce(String(localized: "Copied", bundle: .module))
        return true
    }

    /// Returns `text` formatted for clipboard copy, applying `formulaDelimiter` consistently to recognized math lines.
    func formattedTextForCopy() -> String {
        Self.formatFormulas(
            in: text, lines: lines, edited: edited || source != .device,
            delimiter: formulaDelimiter(), lineRanges: lineRanges, formulas: formulas
        )
    }

    static func formatFormulas(
        in text: String, lines: [OCRLine], edited: Bool, delimiter: FormulaDelimiter,
        lineRanges: [NSRange]? = nil, formulas: [FormulaMerge.Formula] = []
    ) -> String {
        guard !edited, lines.contains(where: { $0.math != nil }) else { return text }
        if let formatted = formatPureFormulaLines(in: text, lines: lines, delimiter: delimiter) { return formatted }
        guard delimiter != .raw, let ranges = recognizedMathRanges(in: text, lines: lines, lineRanges: lineRanges) else { return text }
        // FormulaMerge marks a whole row, including prices and prose. Match its actual payloads.
        // A price can precede a formula's opening dollar, so consider overlapping candidates.
        let payloads = Set(formulas.map { formula in
            let latex = formula.latex.trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = latex.last, ".,;:".contains(end), latex.count > 1, latex.dropLast().last != "\\" {
                return String(latex.dropLast())
            }
            return latex
        })
        let pattern = #"(?=(?<!\\)(\$\$((?:\\.|[^$\\\n])+)\$\$|\$((?:\\.|[^$\\\n])+)\$))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for range in ranges where range.location >= 0 && NSMaxRange(range) <= ns.length {
            for match in regex.matches(in: text, range: range) {
                let span = match.range(at: 1)
                guard span.location >= cursor else { continue }
                let display = match.range(at: 2).location != NSNotFound
                let inner = ns.substring(with: match.range(at: display ? 2 : 3))
                if !display {
                    if payloads.isEmpty {
                        // Older lines can lack the separate formula list. Apply the same price
                        // exclusions as TranslationUnits to those lines.
                        guard inner.first?.isWhitespace == false, inner.last?.isWhitespace == false,
                              NSMaxRange(span) == ns.length || !(ns.substring(from: NSMaxRange(span)).first?.isWholeNumber ?? false)
                        else { continue }
                    } else if !payloads.contains(inner) {
                        continue
                    }
                }
                result += ns.substring(with: NSRange(location: cursor, length: span.location - cursor))
                result += delimiter.wrap(inner)
                cursor = NSMaxRange(span)
            }
        }
        return result + ns.substring(from: cursor)
    }

    private static func formatPureFormulaLines(in text: String, lines: [OCRLine], delimiter: FormulaDelimiter) -> String? {
        let nonEmpty = text.split(separator: "\n", omittingEmptySubsequences: true)
        let pureFormulaLines = !nonEmpty.isEmpty && lines.allSatisfy { $0.math != nil }
            && nonEmpty.allSatisfy { Self.unwrappedMath(String($0)) != nil }
        guard pureFormulaLines else { return nil }
        return text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { segment -> String in
                if let inner = Self.unwrappedMath(String(segment)) {
                    return delimiter.wrap(inner)
                }
                return String(segment)
            }
            .joined(separator: "\n")
    }

    private static func recognizedMathRanges(in text: String, lines: [OCRLine], lineRanges: [NSRange]?) -> [NSRange]? {
        if let lineRanges, lineRanges.count == lines.count {
            return zip(lines, lineRanges).compactMap { $0.math != nil ? $1 : nil }
        }
        let segments = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard segments.count == lines.count else { return nil }
        var ranges: [NSRange] = []
        var offset = 0
        for (index, segment) in segments.enumerated() {
            let length = (String(segment) as NSString).length
            if lines[index].math != nil {
                ranges.append(NSRange(location: offset, length: length))
            }
            offset += length + 1
        }
        return ranges
    }

    private static func unwrappedMath(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$"), trimmed.count >= 4 {
            return String(trimmed.dropFirst(2).dropLast(2))
        }
        if trimmed.hasPrefix("$"), trimmed.hasSuffix("$"), trimmed.count >= 2,
           !trimmed.dropFirst().dropLast().contains("$") {
            return String(trimmed.dropFirst().dropLast())
        }
        if trimmed.hasPrefix(#"\("#), trimmed.hasSuffix(#"\)"#), trimmed.count >= 4 {
            return String(trimmed.dropFirst(2).dropLast(2))
        }
        return nil
    }

    func copyText() {
        guard !text.isEmpty else { return }
        let output = formattedTextForCopy()
        guard write({ $0.setString(output, forType: .string) }) else { return }
        flashCopied(String(localized: "Copied", bundle: .module))
    }

    func copyTranslation() {
        guard translates, let translation, !translation.outcome.translations.isEmpty,
              write({ $0.setString(translation.text, forType: .string) }) else { return }
        flashCopied(String(localized: "Translation copied", bundle: .module))
    }

    /// What the toolbar's Copy does now: the translation, the table, or the text.
    var canCopy: Bool {
        guard phase == .ready else { return false }
        if translates {
            return translation.map { !$0.outcome.translations.isEmpty } ?? false
        }
        if pane == .table {
            return currentTable != nil
        }
        return !text.isEmpty
    }

    func copyShown() {
        commitPendingTableEdit?()
        if translates {
            copyTranslation()
        } else if pane == .table {
            copyTable()
        } else {
            copyText()
        }
    }

    /// The table as spreadsheets paste it (tab-separated and HTML), with Markdown as its plain text.
    private func copyTable() {
        guard let table = currentTable else { return }
        guard write({ item in
            item.setString(table.tsv, forType: NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text"))
                && item.setString(table.html, forType: .html)
                && item.setString(table.markdown, forType: .string)
        }) else { return }
        flashCopied(String(localized: "Table copied", bundle: .module))
    }

    /// One format of the table, from the buttons under it, which show the copy themselves.
    /// - Returns: whether anything was copied.
    @discardableResult
    func copyTable(as format: TableFormat) -> Bool {
        commitPendingTableEdit?()
        guard let table = currentTable else { return false }
        let output: String = switch format {
        case .markdown: table.markdown
        case .csv: table.csv
        case .tsv: table.tsv
        }
        guard write({ item in
            if format == .tsv,
               !item.setString(output, forType: NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text")) { return false }
            return item.setString(output, forType: .string)
        }) else { return false }
        announce(String(localized: "Table copied", bundle: .module))
        return true
    }

    /// Exports the current table as an RFC-4180 CSV file via `NSSavePanel`.
    func exportTableCSV() {
        commitPendingTableEdit?()
        guard let table = currentTable else { return }
        let csv = table.csv
        let directory = settings.exportDirectory
        Task { [weak self] in
            let url = await SavePanel.ask(
                name: String(localized: "Table", bundle: .module),
                types: [.commaSeparatedText],
                directory: directory
            )
            guard let url else { return }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
                self?.announce(String(localized: "Table exported as CSV", bundle: .module))
            } catch {
                Log.capture.error("Could not export table as CSV: \(error.localizedDescription, privacy: .public)")
                self?.showNotice(String(localized: "Couldn’t export the table.", bundle: .module))
            }
        }
    }

    @discardableResult
    func copy(_ string: String) -> Bool {
        guard write({ $0.setString(string, forType: .string) }) else { return false }
        announce(String(localized: "Copied", bundle: .module))
        return true
    }

    private func write(_ fill: (NSPasteboardItem) -> Bool) -> Bool {
        let item = NSPasteboardItem()
        guard fill(item), pasteboard.writeOCRItem(item) else {
            copyFailed(String(localized: "Couldn’t copy", bundle: .module))
            return false
        }
        return true
    }

    private func copyFailed(_ message: String) {
        copiedReset?.cancel()
        copied = false
        showNotice(message)
    }

    private func flashCopied(_ announcement: String) {
        copied = true
        announce(announcement)
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.copied = false
        }
    }
}
