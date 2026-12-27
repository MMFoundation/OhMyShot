import Foundation
import Synchronization
import Testing
@testable import OMSCore

private let fixedPictureDate = Date(timeIntervalSince1970: 1_700_000_000)

private func setPictureDate(_ url: URL) throws {
    try FileManager.default.setAttributes([.modificationDate: fixedPictureDate], ofItemAtPath: url.path(percentEncoded: false))
}

private func overwritePicture(_ url: URL, replacingFile: Bool) throws {
    if replacingFile {
        try Data([2]).write(to: url, options: .atomic)
    } else {
        let file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: Data([2]))
        try file.close()
    }
    try setPictureDate(url)
}

struct HistoryTextTests {
    private func screenshot(in store: HistoryStore, _ byte: UInt8 = 1) throws -> HistoryItem {
        try store.add(data: Data([byte]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
    }

    private func read(_ text: String, of item: HistoryItem, in store: HistoryStore) throws {
        try store.setText(text, of: item, readFrom: #require(store.stamp(of: item)))
    }

    @Test func textBelongsToThePictureItWasReadFrom() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try screenshot(in: store)
        #expect(store.text(of: item) == nil)
        #expect(store.needingText(store.items()).map(\.id) == [item.id])
        try read("Hello 你好", of: item, in: store)
        #expect(store.text(of: item) == "Hello 你好")
        #expect(store.needingText(store.items()).isEmpty)
        // Kept beside the capture, and never listed as a record.
        #expect(store.items().count == 1)
    }

    @Test func textReadBeforeThePictureChangedIsReadAgain() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try screenshot(in: store)
        let stamp = try #require(store.stamp(of: item))
        // Marked up (a redaction, say) after the reading began: what was read is not the picture any more.
        let marked = try store.replaceImage(of: item, with: Data([9, 9]), pixelWidth: 1, pixelHeight: 1, annotations: Data())
        try store.setText("secret", of: item, readFrom: stamp)
        #expect(store.text(of: marked) == nil)
        #expect(store.needingText(store.items()).map(\.id) == [item.id])
    }

    @Test(arguments: [false, true])
    func aSameLengthEditWithTheDateRestoredInvalidatesKeptText(replacingFile: Bool) throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try screenshot(in: store), url = store.fileURL(for: item)
        try setPictureDate(url)
        let before = try #require(store.stamp(of: item))
        try store.setText("secret", of: item, readFrom: before)
        let reopened = HistoryStore(directory: store.directory)
        #expect(reopened.text(of: item) == "secret")
        try overwritePicture(url, replacingFile: replacingFile)
        let after = try #require(reopened.stamp(of: item))
        #expect(after.size == before.size && after.modified == before.modified)
        #expect(after != before)
        #expect(reopened.text(of: item) == nil)
        #expect(reopened.needingText([item]) == [item])
        try reopened.setText("redacted", of: item, readFrom: after)
        #expect(reopened.text(of: item) == "redacted")
    }

    @Test func markingUpOrPuttingBackAsTakenNeedsTheTextReadAgain() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try screenshot(in: store)
        try read("as taken", of: item, in: store)
        let marked = try store.replaceImage(of: item, with: Data([9, 9]), pixelWidth: 1, pixelHeight: 1, annotations: Data())
        #expect(store.text(of: marked) == nil)
        try read("with marks", of: marked, in: store)
        #expect(store.text(of: marked) == "with marks")
        let restored = try store.restoreOriginal(of: marked)
        #expect(store.text(of: restored) == nil)
    }

    @Test func flatteningKeepsTheText() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try screenshot(in: store)
        let marked = try store.replaceImage(of: item, with: Data([9, 9]), pixelWidth: 1, pixelHeight: 1, annotations: Data())
        try read("with marks", of: marked, in: store)
        store.flatten(marked)
        #expect(store.text(of: marked) == "with marks")
    }

    @Test func deletingOrTrashingTakesTheTextWithIt() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let deleted = try screenshot(in: store, 1), trashed = try screenshot(in: store, 2)
        try read("one", of: deleted, in: store)
        try read("two", of: trashed, in: store)
        store.delete(deleted)
        try store.moveToTrash(trashed) { url in
            try FileManager.default.moveItem(at: url, to: store.directory.appending(path: "test-trash"))
        }
        for item in [deleted, trashed] {
            #expect(!FileManager.default.fileExists(atPath: store.textURL(for: item).path(percentEncoded: false)))
        }
    }

    @Test func recordingsHaveNoTextToRead() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try store.add(data: Data([1]), fileExtension: "mp4", kind: .recording, pixelWidth: 1, pixelHeight: 1, appName: nil, duration: 3)
        #expect(store.needingText(store.items()).isEmpty)
    }

    @Test func onceAPackIsThereOnlyChineseAndJapaneseReadWithoutItAreReadAgain() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let chinese = try screenshot(in: store, 1), japanese = try screenshot(in: store, 2), english = try screenshot(in: store, 3)
        try read("打开设置", of: chinese, in: store)
        try read("保存したい", of: japanese, in: store)
        try read("Open Settings 首", of: english, in: store)
        // Without a pack, nothing is waiting.
        #expect(store.needingText(store.items()).isEmpty)
        let waiting = Set(store.needingText(store.items(), reading: "ppocr-v6-small/1").map(\.id))
        #expect(waiting == [chinese.id, japanese.id])
        // The text it reads stays what was found.
        #expect(store.text(of: chinese) == "打开设置")
        // Han or kana count side by side: one alone is Vision's reading of a formula's symbol or an icon.
        #expect(!HistoryText.mayReadBetter("For a quadratic L（z）=臺a「Ax\n7<2/入max（A）."))
        #expect(HistoryText.mayReadBetter("Open 设置 now") && HistoryText.mayReadBetter("设 置"))
        #expect(!HistoryText.mayReadBetter("设\n置"))
    }

    @Test func textReadWithThePackIsReadAgainOnlyByAnotherVersionOfIt() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try screenshot(in: store)
        try store.setText("打开设置", of: item, readFrom: #require(store.stamp(of: item)), reading: "ppocr-v6-small/1")
        #expect(store.needingText(store.items(), reading: "ppocr-v6-small/1").isEmpty)
        // The pack removed: what it read is kept.
        #expect(store.needingText(store.items()).isEmpty)
        #expect(store.needingText(store.items(), reading: "ppocr-v6-small/2").map(\.id) == [item.id])
    }

    @Test func textKeptBeforeReadingsWereNamedReadsAsVisionAlone() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try screenshot(in: store)
        let picture = store.fileURL(for: item)
        try setPictureDate(picture)
        let stamp = try #require(store.stamp(of: item))
        let old = #"{"version":1,"stamp":{"size":\#(stamp.size),"modified":\#(stamp.modified)},"text":"打开设置"}"#
        try Data(old.utf8).write(to: store.textURL(for: item))
        #expect(store.text(of: item) == "打开设置")
        #expect(store.needingText(store.items(), reading: "ppocr-v6-small/1").map(\.id) == [item.id])
        try overwritePicture(picture, replacingFile: false)
        #expect(store.text(of: item) == nil)
        #expect(store.needingText([item]) == [item])
    }
}

struct HistorySearchTests {
    private func entry(_ text: String, app: String? = nil, windowTitle: String? = nil, fileName: String? = nil) -> HistorySearch.Entry {
        var folding = HistorySearch.Folding()
        return HistorySearch.Entry(text: text, appName: app, windowTitle: windowTitle, fileName: fileName, folding: &folding)
    }

    private func finds(_ query: String, in text: String, app: String? = nil, windowTitle: String? = nil, fileName: String? = nil) -> Bool {
        HistorySearch.match(HistorySearch.terms(in: query), in: entry(text, app: app, windowTitle: windowTitle, fileName: fileName)) != nil
    }

    @Test func spacesLineBreaksAndPunctuationDoNotCount() {
        #expect(finds("设置通用", in: "设置 › 通用 › 软件更新"))
        #expect(finds("设置通用", in: "设置，通用"))
        #expect(finds("软件更新", in: "软件\n更新"))
        #expect(finds("用户名morax", in: "用户名：morax"))
        #expect(finds("hello world", in: "say helloworld"))
    }

    @Test func caseWidthAndLatinDiacriticsDoNotCount() {
        #expect(finds("hello", in: "ＨＥＬＬＯ"))
        #expect(finds("HELLO", in: "hello"))
        #expect(finds("cafe", in: "Café"))
        #expect(finds("ｶﾀｶﾅ", in: "カタカナ"))
    }

    @Test func traditionalChineseIsFoundBySimplified() {
        #expect(finds("电脑设定", in: "電腦設定與網路連線"))
        #expect(finds("電腦", in: "电脑"))
    }

    @Test func kanaKeepTheirVoicingMarks() {
        #expect(!finds("か", in: "が"))
        #expect(finds("が", in: "がっこう"))
    }

    @Test func everyWordMustBeFoundInTheTextOrTheAppsName() {
        #expect(finds("safari 登录", in: "请登录", app: "Safari"))
        #expect(!finds("safari 注册", in: "请登录", app: "Safari"))
        let byApp = HistorySearch.match(HistorySearch.terms(in: "safari"), in: entry("", app: "Safari"))
        #expect(byApp == HistorySearch.Match(excerpt: nil))
    }

    @Test func windowTitleAndFileNameAreSearchable() {
        #expect(finds("roadmap", in: "", app: "Safari", windowTitle: "Q4 Product Roadmap — Notion", fileName: "OhMyShot 2026.png"))
        #expect(finds("invoice 2026", in: "", app: "Preview", windowTitle: nil, fileName: "Invoice_2026-04.png"))
        #expect(finds("safari roadmap invoice", in: "Total due", app: "Safari", windowTitle: "Roadmap", fileName: "invoice.png"))
        #expect(!finds("missingterm", in: "Total due", app: "Safari", windowTitle: "Roadmap", fileName: "invoice.png"))
    }

    @Test func aQueryOfNothingToLookForHasNoTerms() {
        #expect(HistorySearch.terms(in: "  ").isEmpty)
        #expect(HistorySearch.terms(in: "，。!?").isEmpty)
        #expect(HistorySearch.match([], in: entry("anything")) == nil)
    }

    @Test func theExcerptIsTheLineAroundWhatWasFound() throws {
        let match = try #require(HistorySearch.match(HistorySearch.terms(in: "brown"), in: entry("first line\nThe quick brown fox jumps\nlast")))
        #expect(match.excerpt == HistorySearch.Excerpt(continuesBefore: false, before: "The quick ", found: "brown", after: " fox jumps"))
    }

    @Test func theExcerptStartsShortlyBeforeWhatWasFound() throws {
        let text = "This line has many words before the word that is wanted here"
        let match = try #require(HistorySearch.match(HistorySearch.terms(in: "wanted"), in: entry(text)))
        let excerpt = try #require(match.excerpt)
        #expect(excerpt.continuesBefore)
        #expect(excerpt.before.count <= HistorySearch.before)
        #expect(excerpt.found == "wanted")
        #expect(excerpt.after == " here")
    }

    @Test func chineseBeforeWhatWasFoundTakesTwiceTheRoom() throws {
        let text = "这一行在要找的词前面有很多很多的中文字符然后才是目标词语"
        let match = try #require(HistorySearch.match(HistorySearch.terms(in: "目标"), in: entry(text)))
        let excerpt = try #require(match.excerpt)
        #expect(excerpt.continuesBefore)
        #expect(excerpt.before.count == HistorySearch.before / 2)
        #expect(excerpt.found == "目标")
    }

    @Test func whatWasFoundOverALineBreakIsShownOnOneLine() throws {
        let match = try #require(HistorySearch.match(HistorySearch.terms(in: "软件更新"), in: entry("检查软件\n更新")))
        #expect(match.excerpt?.found == "软件 更新")
        #expect(match.excerpt?.before == "检查")
    }

    @Test func searchingAHistoryOfLongTextsIsQuick() {
        var folding = HistorySearch.Folding()
        let page = (0..<400).map { "第\($0)行 The quick brown fox jumps over the lazy dog 敏捷的棕色狐狸跳过了懒狗" }.joined(separator: "\n")
        let entries = (0..<300).map { HistorySearch.Entry(text: page + " zebra\($0)", appName: "Safari", folding: &folding) }
        let terms = HistorySearch.terms(in: "懒狗 lazy zebra299")
        let started = ContinuousClock.now
        let found = entries.filter { HistorySearch.match(terms, in: $0) != nil }
        let elapsed = ContinuousClock.now - started
        #expect(found.count == 1)
        // About 7 MB of text: typing must not stall the window (measured in Debug).
        #expect(elapsed < .milliseconds(500), "searching took \(elapsed)")
    }
}

/// The reader's plumbing, with a shell script standing in for the text reader.
@Suite(.serialized)
@MainActor
struct HistoryTextReaderTests {
    private let resources = ActiveResources()

    /// A stand-in reader answering "read <id>" for each picture, or, with `answering`, for that many and then
    /// exiting; in its first `failingRuns` runs it answers each with an error instead, as a reading that timed out
    /// does. It records each start and the ID of any job it took just before exiting without an answer.
    private func fakeReader(
        in directory: URL, answering limit: Int? = nil, failingRuns: Int = 0, holdFirstRun: Bool = false
    ) throws -> (helper: URL, starts: URL) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let helper = directory.appending(path: "fake-reader.sh"), starts = directory.appending(path: "starts")
        let stop = limit.map { """
        if [ "$n" -ge \($0) ]; then
          echo "$id" >> '\(starts.appendingPathExtension("unanswered").path(percentEncoded: false))'
          exit 0
        fi
        """ } ?? ""
        // The first start marks the hold itself. A second process must never take it after the first was stopped.
        let started = "echo started >> '\(starts.path(percentEncoded: false))'"
        let hold = holdFirstRun ? """
        if [ ! -s '\(starts.path(percentEncoded: false))' ]; then
          \(started)
          while :; do sleep 0.02; done
        fi
        """ : ""
        let script = """
        #!/bin/sh
        \(hold)
        \(started)
        runs=0
        while IFS= read -r start; do runs=$((runs + 1)); done < '\(starts.path(percentEncoded: false))'
        n=0
        while IFS= read -r line; do
          rest=${line#*'"id":"'}
          id=${rest%%'"'*}
          \(stop)
          if [ "$runs" -le \(failingRuns) ]; then
            printf '{"id":"%s","error":"timedOut"}\\n' "$id"
          else
            printf '{"id":"%s","text":"read %s"}\\n' "$id" "$id"
          fi
          n=$((n + 1))
        done
        """
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path(percentEncoded: false))
        return (helper, starts)
    }

    private func settled(_ reader: HistoryTextReader, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await requireEventually({
            !reader.isReading && reader.reading == 0 && resources.snapshot[.helperProcess] == nil
        }, sourceLocation: sourceLocation)
    }

    private func unanswered(_ starts: URL) throws -> [String] {
        try String(contentsOf: starts.appendingPathExtension("unanswered"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private func starts(_ url: URL) -> Int {
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    @Test(.timeLimit(.minutes(1))) func everyScreenshotWaitingIsReadInOneRunThatEnds() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let one = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let two = try store.add(data: Data([2]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        _ = try store.add(data: Data([3]), fileExtension: "mp4", kind: .recording, pixelWidth: 1, pixelHeight: 1, appName: nil, duration: 1)
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"))
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        var told: [UUID] = []
        let (finalAnswer, signal) = AsyncStream<Bool>.makeStream()
        defer { signal.finish() }
        reader.onRead = { [weak reader] id in
            told.append(id)
            if let reader, reader.reading == 0 { signal.yield(reader.isReading) }
        }
        reader.readNow()
        // Capture the in-flight flag inside onRead, even if the helper has exited before this task resumes.
        var answers = finalAnswer.makeAsyncIterator()
        let finalAnswerInFlight = await answers.next()
        #expect(finalAnswerInFlight == true)
        try await settled(reader)
        #expect(store.text(of: one) == "read \(one.id.uuidString)")
        #expect(store.text(of: two) == "read \(two.id.uuidString)")
        #expect(told.count == 2)
        #expect(Set(told) == [one.id, two.id])
        #expect(!reader.isReading && resources.snapshot[.helperProcess] == nil)
        // Nothing left waiting: asking again starts nothing.
        reader.readNow()
        try await settled(reader)
        #expect(starts(startsFile) == 1)
    }

    @Test func aReaderThatStopsAfterTheFirstJobDoesNotEndTheApp() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        // More than the pipe holds (64 KB), so writing it outlives a reader that is gone.
        for index in 0..<700 {
            _ = try store.add(
                data: Data([UInt8(index % 256)]), name: "A long name for a capture in the history \(index)", fileExtension: "png",
                kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil, date: Date(timeIntervalSinceReferenceDate: Double(index))
            )
        }
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"), answering: 0)
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        reader.readNow()
        try await settled(reader)
        try #require(starts(startsFile) == 1)
        let captures = store.items()
        let first = try #require(captures.first)
        #expect(try unanswered(startsFile) == [first.id.uuidString])
        #expect(store.needingText(captures).count == 700)
    }

    @Test func readingNowStopsAReadingInTheBackgroundAndGoesOnAtOnce() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let items = try (1...6).map { try store.add(data: Data([UInt8($0)]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil) }
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"), holdFirstRun: true)
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        reader.read(priority: .background)
        #expect(reader.isReading)
        // A background process can be throttled while the other suites are busy.
        try await requireEventually(timeout: .seconds(15)) { starts(startsFile) > 0 }
        try #require(starts(startsFile) == 1)
        #expect(reader.isReading && reader.reading == items.count)
        // History opens.
        reader.readNow()
        try await settled(reader)
        #expect(starts(startsFile) == 2)
        #expect(items.allSatisfy { store.text(of: $0) != nil })
    }

    private func readAndSettle(_ reader: HistoryTextReader, now: Bool = false, retrying: Bool = false) async throws {
        if now { reader.readNow(retryingFailed: retrying) } else { reader.read(priority: .utility) }
        try await settled(reader)
    }

    @Test func aCaptureTheReaderFailedOnIsTriedAgainAtTheNextReading() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        // The first reading times out (Vision compiling its models after a cleaner emptied the caches).
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"), failingRuns: 1)
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        try await readAndSettle(reader)
        #expect(store.text(of: item) == nil)
        // The next capture's reading, not the app's next run, reads it.
        try await readAndSettle(reader)
        #expect(starts(startsFile) == 2)
        #expect(store.text(of: item) == "read \(item.id.uuidString)")
    }

    @Test func aCaptureThatKeepsFailingWaitsForHistoryToOpenAfterThreeTries() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"), failingRuns: HistoryTextReader.maxAttempts)
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        for _ in 0..<HistoryTextReader.maxAttempts + 1 {
            try await readAndSettle(reader)
        }
        // Not sent a fourth time after a capture, nor while History is open and a capture comes in.
        try await readAndSettle(reader, now: true)
        #expect(starts(startsFile) == HistoryTextReader.maxAttempts)
        #expect(store.text(of: item) == nil)
        // History opening sends it once more.
        try await readAndSettle(reader, now: true, retrying: true)
        #expect(starts(startsFile) == HistoryTextReader.maxAttempts + 1)
        #expect(store.text(of: item) == "read \(item.id.uuidString)")
    }

    @Test func aReaderThatStopsPartwayCountsATryOnlyForTheCaptureItHad() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let items = try (0...HistoryTextReader.maxAttempts).map { index in
            try store.add(
                data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil,
                date: Date(timeIntervalSinceReferenceDate: -Double(index))
            )
        }
        // The last capture must survive a full retry budget's worth of earlier exits.
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"), answering: 1)
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        var read: [UUID] = []
        reader.onRead = { read.append($0) }
        for (index, item) in items.enumerated() {
            try await readAndSettle(reader)
            #expect(read == items.prefix(index + 1).map(\.id))
            #expect(store.text(of: item) == "read \(item.id.uuidString)")
        }
        #expect(starts(startsFile) == items.count)
        #expect(try unanswered(startsFile) == items.dropFirst().map { $0.id.uuidString })
    }

    @Test func exitingWithoutAnAnswerUsesUpTheFirstCapturesRetryBudget() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"), answering: 0)
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        let budget = HistoryTextReader.maxAttempts
        for _ in 0...budget { try await readAndSettle(reader) }
        #expect(starts(startsFile) == budget)
        #expect(try unanswered(startsFile) == Array(repeating: item.id.uuidString, count: budget))
        #expect(store.text(of: item) == nil)
        try await readAndSettle(reader, now: true, retrying: true)
        #expect(starts(startsFile) == budget + 1)
        #expect(try unanswered(startsFile) == Array(repeating: item.id.uuidString, count: budget + 1))
    }

    @Test func afterTheFirstReadOnlyQueuedScreenshotsAreChecked() async throws {
        let listings = Mutex(0)
        let store = HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "IncrementalOCR-\(UUID())"), listingDirectory: { path in
            listings.withLock { $0 += 1 }
            return try FileManager.default.contentsOfDirectory(atPath: path)
        }, writingRecords: { try $0.write(to: $1, options: .atomic) })
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let original = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"))
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        var read: [UUID] = []
        reader.onRead = { read.append($0) }
        reader.readNow()
        try await settled(reader)
        try FileManager.default.removeItem(at: store.textURL(for: original))

        let new = try store.add(data: Data([2]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        reader.enqueue(new, immediately: false)
        reader.enqueue(new, immediately: true)
        try await settled(reader)
        #expect(read == [original.id, new.id])
        #expect(store.text(of: original) == nil)
        #expect(store.text(of: new) != nil)

        let edited = try store.replacePicture(of: original, with: Data([3, 4]), pixelWidth: 2, pixelHeight: 1)
        reader.enqueue(edited, immediately: true)
        try await settled(reader)
        #expect(read == [original.id, new.id, original.id])
        #expect(store.text(of: edited) != nil)

        reader.enqueue(new, immediately: false)
        store.delete(new)
        let replacement = try store.add(data: Data([5]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        try #require(replacement.fileName == new.fileName)
        reader.readNow()
        try await settled(reader)
        #expect(store.text(of: replacement) == nil)
        #expect(starts(startsFile) == 3)
        #expect(listings.withLock { $0 } == 1)
        reader.readSoon(rescanning: true)
        reader.readNow()
        try await settled(reader)
        #expect(read.last == replacement.id)
        #expect(store.text(of: replacement) != nil)
        #expect(listings.withLock { $0 } == 2)
    }

    @Test(arguments: [false, true])
    func anEditWhileReadingDiscardsTheOldAnswerAndReadsTheNewPicture(externalEdit: Bool) async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let original = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let picture = store.fileURL(for: original)
        try setPictureDate(picture)
        let release = store.directory.appending(path: "answer-now")
        let first = store.directory.appending(path: "first-run")
        let helper = store.directory.appending(path: "reader.sh")
        try """
        #!/bin/sh
        if [ ! -f '\(first.path(percentEncoded: false))' ]; then
          : > '\(first.path(percentEncoded: false))'
          while [ ! -f '\(release.path(percentEncoded: false))' ]; do sleep 0.01; done
          exec /usr/bin/sed -n 's/.*"id":"\\([^"]*\\)".*/{"id":"\\1","text":"stale"}/p'
        fi
        exec /usr/bin/sed -n 's/.*"id":"\\([^"]*\\)".*/{"id":"\\1","text":"current"}/p'
        """.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path(percentEncoded: false))
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        var read: [UUID] = []
        reader.onRead = { read.append($0) }
        reader.readNow()
        try await requireEventually { reader.reading == 1 }
        let edited: HistoryItem
        if externalEdit {
            try overwritePicture(picture, replacingFile: false)
            edited = original
        } else {
            edited = try store.replacePicture(of: original, with: Data([2, 3]), pixelWidth: 2, pixelHeight: 1)
        }
        reader.enqueue(edited, immediately: true)
        try Data().write(to: release)
        try await settled(reader)
        #expect(read == [original.id])
        #expect(store.text(of: edited) == "current")
    }

    @Test func changingModelRevisionReconcilesTheWholeHistory() async throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let stamp = try #require(store.stamp(of: item))
        try store.setText("打开设置", of: item, readFrom: stamp)
        let (helper, startsFile) = try fakeReader(in: store.directory.appending(path: "bin"))
        var pack: TextReaderPack?
        let reader = HistoryTextReader(store: store, helper: helper, pack: { pack }, resources: resources)
        defer { reader.stop() }
        reader.readNow()
        try await settled(reader)
        #expect(starts(startsFile) == 0)
        for revision in ["one", "two"] {
            pack = TextReaderPack(folder: store.directory, reading: revision)
            reader.readNow()
            try await settled(reader)
            #expect(store.text(of: item) == "read \(item.id.uuidString)")
            try store.setText("打开设置", of: item, readFrom: stamp, reading: revision)
            reader.readNow()
            try await settled(reader)
        }
        #expect(starts(startsFile) == 2)
    }

    @Test func aFailedFirstListingIsRetriedAtTheNextReading() async throws {
        let listings = Mutex(0)
        let store = HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "OCRListingRetry-\(UUID())"), listingDirectory: { path in
            let first = listings.withLock { $0 += 1; return $0 == 1 }
            if first { throw CocoaError(.fileReadNoPermission) }
            return try FileManager.default.contentsOfDirectory(atPath: path)
        }, writingRecords: { try $0.write(to: $1, options: .atomic) })
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let existing = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        let (helper, _) = try fakeReader(in: store.directory.appending(path: "bin"))
        let reader = HistoryTextReader(store: store, helper: helper, resources: resources)
        defer { reader.stop() }
        reader.readNow()
        try await settled(reader)
        #expect(store.text(of: existing) == nil)
        let new = try store.add(data: Data([2]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        reader.enqueue(new, immediately: true)
        try await settled(reader)
        #expect(store.text(of: existing) != nil && store.text(of: new) != nil)
        #expect(listings.withLock { $0 } == 2)
    }
}
