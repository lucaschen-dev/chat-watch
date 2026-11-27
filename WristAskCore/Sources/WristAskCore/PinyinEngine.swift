import Foundation

/// One thing the keyboard can offer for the pinyin typed so far.
public struct PinyinCandidate: Equatable, Sendable {
    public let text: String
    /// How many typed letters (or keys) this choice uses up, counted from the
    /// start. Anything after that stays in the buffer for the next choice.
    public let consumed: Int

    public init(text: String, consumed: Int) {
        self.text = text
        self.consumed = consumed
    }
}

/// What a run of nine-key presses could mean.
public struct NineKeyComposition: Equatable, Sendable {
    public let candidates: [PinyinCandidate]
    /// The pinyin the first candidate stands for, to show while typing. Keys are
    /// ambiguous (6 is m, n or o), so this is a reading, not what was pressed.
    public let reading: String

    public static let empty = NineKeyComposition(candidates: [], reading: "")
}

public enum PinyinLexiconError: Error, Equatable {
    case malformed
}

/// Turns typed pinyin into Chinese candidates, the way a phone keyboard does:
/// whole words (`mingtian`), first letters only (`mt`), unfinished words
/// (`mingt`), and a best guess for a whole sentence typed in one go.
///
/// The same search runs over two alphabets: pinyin letters, and the keys of a
/// nine-key pad, where each key stands for three or four letters.
///
/// It searches the file made by `Tools/build_lexicon.py` in place. Nothing is
/// parsed at launch, which matters on a watch.
public final class PinyinEngine: @unchecked Sendable {
    private let storage: NSData
    private let base: UnsafeRawPointer

    private let letters: Space
    private let nineKey: Space
    private let wordStarts: Int
    private let wordBlob: Int
    private let logProbabilities: Int

    private static let maxSyllableLength = 6
    private static let maxWordSyllables = 4
    private static let maxInput = 60

    /// The digit a nine-key pad uses for each letter, a to z.
    private static let nineKeyDigits: [UInt8] = Array("22233344455566677778889999".utf8)

    public convenience init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public init(data: Data) throws {
        let storage = data as NSData
        let base = storage.bytes
        let length = storage.length
        func u32(_ offset: Int) -> Int { Int(base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }

        guard length >= 48,
              base.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == 0x5950_4157, // "WAPY"
              u32(4) == 2
        else { throw PinyinLexiconError.malformed }
        let count = u32(8)
        let syllableCount = u32(12)
        let nineSyllableCount = u32(16)
        let blobSizes = (0..<7).map { u32(20 + 4 * $0) }
        guard count > 0, count < 1 << 24, syllableCount > 0, nineSyllableCount > 0 else {
            throw PinyinLexiconError.malformed
        }

        var offset = 48
        func take(_ bytes: Int) -> Int {
            defer { offset += bytes }
            return offset
        }
        let keyStarts = take(4 * (count + 1))
        let wordStarts = take(4 * (count + 1))
        let logProbabilities = take(4 * count)
        let initialStarts = take(4 * (count + 1))
        let initialEntries = take(4 * count)
        let syllableStarts = take(4 * (syllableCount + 1))
        let nineStarts = take(4 * (count + 1))
        let nineEntries = take(4 * count)
        let nineInitialStarts = take(4 * (count + 1))
        let nineInitialEntries = take(4 * count)
        let nineSyllableStarts = take(4 * (nineSyllableCount + 1))
        let blobs = blobSizes.map { take(($0 + 3) & ~3) }
        guard offset == length else { throw PinyinLexiconError.malformed }

        self.storage = storage
        self.base = base
        self.wordStarts = wordStarts
        self.wordBlob = blobs[1]
        self.logProbabilities = logProbabilities
        letters = Space(
            keys: ByteTable(base: base, starts: keyStarts, blob: blobs[0], count: count), keyEntries: nil,
            initials: ByteTable(base: base, starts: initialStarts, blob: blobs[2], count: count),
            initialEntries: initialEntries,
            syllables: ByteTable(base: base, starts: syllableStarts, blob: blobs[3], count: syllableCount)
        )
        nineKey = Space(
            keys: ByteTable(base: base, starts: nineStarts, blob: blobs[4], count: count), keyEntries: nineEntries,
            initials: ByteTable(base: base, starts: nineInitialStarts, blob: blobs[5], count: count),
            initialEntries: nineInitialEntries,
            syllables: ByteTable(base: base, starts: nineSyllableStarts, blob: blobs[6], count: nineSyllableCount)
        )
    }

    /// Whether a character can be part of the pinyin buffer.
    public static func isPinyinLetter(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return value >= 97 && value <= 122
    }

    /// The nine-key digits that spell some pinyin: `"nihao"` gives `"64426"`.
    public static func nineKeys(for pinyin: String) -> String {
        String(decoding: pinyin.lowercased().utf8.compactMap { byte in
            byte >= 97 && byte <= 122 ? nineKeyDigits[Int(byte) - 97] : nil
        }, as: UTF8.self)
    }

    // MARK: Lookup

    /// Candidates for the letters typed so far, best first. Letters outside a–z are ignored.
    public func candidates(for input: String, limit: Int = 48) -> [PinyinCandidate] {
        let typed = Array(input.lowercased().utf8.filter { $0 >= 97 && $0 <= 122 }.prefix(Self.maxInput))
        guard !typed.isEmpty, limit > 0 else { return [] }
        return typed.withUnsafeBufferPointer { search($0, in: letters, limit: limit) }.map(\.candidate)
    }

    /// Candidates for keys pressed on a nine-key pad, as digits 2 to 9. Other characters are ignored.
    public func composition(forKeys digits: String, limit: Int = 48) -> NineKeyComposition {
        let typed = Array(digits.utf8.filter { $0 >= 50 && $0 <= 57 }.prefix(Self.maxInput))
        guard !typed.isEmpty, limit > 0 else { return .empty }
        let found = typed.withUnsafeBufferPointer { search($0, in: nineKey, limit: limit) }
        return NineKeyComposition(candidates: found.map(\.candidate), reading: found.first?.reading() ?? "")
    }

    private struct Found {
        let candidate: PinyinCandidate
        /// Worked out only for the candidate that is shown as being typed.
        let reading: () -> String
    }

    private func search(_ s: UnsafeBufferPointer<UInt8>, in space: Space, limit: Int) -> [Found] {
        let n = s.count
        let keys = space.keys
        func piece(_ from: Int, _ to: Int) -> UnsafeBufferPointer<UInt8> {
            UnsafeBufferPointer(rebasing: s[from..<to])
        }
        func isInitial(_ index: Int) -> Bool { space.startsSyllable[Int(s[index])] }

        // Which stretches are one whole syllable, and which could still become one.
        var syllableEnds = [[Int]](repeating: [], count: n)
        for start in 0..<n {
            for end in (start + 1)...min(n, start + Self.maxSyllableLength)
            where !space.syllables.equalRange(piece(start, end)).isEmpty {
                syllableEnds[start].append(end)
            }
        }

        // The cheapest way to read everything from each position to the end:
        // whole syllables are best, an unfinished one may close the input, and a
        // lone first letter (as in "mt" for 明天) is allowed but costs more.
        let unreachable = Double.infinity
        var tailCost = [Double](repeating: unreachable, count: n + 1)
        tailCost[n] = 0
        for start in stride(from: n - 1, through: 0, by: -1) {
            var best = unreachable
            for end in syllableEnds[start] { best = min(best, 1 + tailCost[end]) }
            if n - start <= Self.maxSyllableLength, !space.syllables.prefixRange(piece(start, n)).isEmpty {
                best = min(best, 1.2)
            }
            if isInitial(start) { best = min(best, 1.6 + tailCost[start + 1]) }
            tailCost[start] = best
        }
        // And the fewest whole syllables that spell everything before a position.
        var headSyllables = [Double](repeating: unreachable, count: n + 1)
        headSyllables[0] = 0
        for start in 0..<n where headSyllables[start] < unreachable {
            for end in syllableEnds[start] {
                headSyllables[end] = min(headSyllables[end], headSyllables[start] + 1)
            }
        }
        let total = tailCost[0]

        var results: [Found] = []
        var seen = Set<String>()
        func add(_ entry: Int, consumed: Int, fromInitials: Bool = false) {
            guard results.count < limit else { return }
            let text = word(entry)
            if seen.insert(text).inserted {
                results.append(Found(candidate: PinyinCandidate(text: text, consumed: consumed)) { [self] in
                    reading(of: entry, length: consumed, fromInitials: fromInitials)
                })
            }
        }

        // 1. A reading of the whole input as several words.
        // A line typed as first letters only ("bjtq") has too many readings for
        // a guess at the whole of it to be worth the first place.
        if n >= 2, let sentence = bestSentence(s, in: space, syllableEnds: syllableEnds),
           sentence.parts.count > 1, sentence.parts.filter(\.fromInitials).count < sentence.parts.count {
            let text = sentence.parts.map { word($0.entry) }.joined()
            seen.insert(text)
            results.append(Found(candidate: PinyinCandidate(text: text, consumed: n)) { [self] in
                sentence.parts.map { reading(of: $0.entry, length: $0.length, fromInitials: $0.fromInitials) }.joined()
            })
        }

        // 2. Words spelled exactly by the input, mixed with words it is the
        // beginning of, most common first: "wo" gives 我, 我们, 我的 before 窝.
        let whole = piece(0, n)
        let exact = keys.equalRange(whole)
        let completions = keys.prefixRange(whole)
        var spelled = Array(exact.prefix(30))
        var lengthened: [Int] = []
        let typedSyllables = headSyllables[n] < unreachable ? Int(headSyllables[n]) : nil
        let completionRows = mostLikely(in: completions.lowerBound + exact.count..<completions.upperBound, in: space, keep: 24)
        for row in completionRows {
            // With whole syllables typed ("ni"), words that go on from there (你们)
            // belong with the exact matches; ones that turn the last syllable into
            // a longer one (年, "nian") are a different reading and come later.
            if let typedSyllables,
               !continuesWithWholeSyllables(row, in: space, after: n, typedSyllables: typedSyllables) {
                if lengthened.count < 8 { lengthened.append(row) }
            } else if spelled.count < exact.prefix(30).count + 12 {
                spelled.append(row)
            }
        }
        let leader = spelled.first
        spelled.sort { logProbability(space.entry($0)) > logProbability(space.entry($1)) }
        if let leader, exact.contains(leader), let position = spelled.firstIndex(of: leader) {
            spelled.remove(at: position)
            spelled.insert(leader, at: 0) // what was typed exactly always leads
        }
        spelled += lengthened

        // 3. Words whose first letters are the input ("mt" for 明天). These lead
        // when the input cannot be the start of a syllable, as with "nh".
        var abbreviated: [Int] = []
        if n >= 2, n <= Self.maxWordSyllables, (0..<n).allSatisfy(isInitial) {
            abbreviated = space.initials.equalRange(whole).prefix(12).map(space.initialEntry)
        }
        let readsAsPinyin = !exact.isEmpty || total <= 1.2
        if !readsAsPinyin {
            for entry in abbreviated { add(entry, consumed: n, fromInitials: true) }
        }
        for row in spelled { add(space.entry(row), consumed: n) }
        if readsAsPinyin {
            for entry in abbreviated { add(entry, consumed: n, fromInitials: true) }
        }

        // 4. Words for the first part of the input, longest first, so a long
        // line can be picked off piece by piece.
        let wholeSyllableCuts = (1..<n).reversed().filter {
            headSyllables[$0] < unreachable && headSyllables[$0] + tailCost[$0] <= total + 0.01
        }
        for cut in stride(from: n - 1, through: 1, by: -1) where results.count < limit {
            if wholeSyllableCuts.contains(cut) {
                // The shortest cut is the first syllable on its own: the way to
                // reach a character no word offers, so it gets the most room.
                let room = cut == wholeSyllableCuts.last ? 24 : (cut == wholeSyllableCuts.first ? 14 : 6)
                for row in keys.equalRange(piece(0, cut)).prefix(room) { add(space.entry(row), consumed: cut) }
            } else if cut >= 2, cut <= Self.maxWordSyllables, (0..<cut).allSatisfy(isInitial),
                      1.6 * Double(cut) + tailCost[cut] <= total + 0.01 {
                for row in space.initials.equalRange(piece(0, cut)).prefix(5) {
                    add(space.initialEntry(row), consumed: cut, fromInitials: true)
                }
            }
        }
        return results
    }

    private struct SentencePart {
        let entry: Int
        /// How much of the input this word accounts for.
        let length: Int
        let fromInitials: Bool
    }

    /// The most probable split of the input into dictionary words.
    private func bestSentence(
        _ s: UnsafeBufferPointer<UInt8>, in space: Space, syllableEnds: [[Int]]
    ) -> (parts: [SentencePart], score: Float)? {
        let n = s.count
        func piece(_ from: Int, _ to: Int) -> UnsafeBufferPointer<UInt8> {
            UnsafeBufferPointer(rebasing: s[from..<to])
        }

        var score = [Float](repeating: -.infinity, count: n + 1)
        var previous = [Int](repeating: -1, count: n + 1)
        var chosen = [Int](repeating: -1, count: n + 1)
        var guessed = [Bool](repeating: false, count: n + 1)
        score[0] = 0

        func offer(_ entry: Int, from start: Int, to end: Int, penalty: Float, fromInitials: Bool = false) {
            let candidate = score[start] + logProbability(entry) - penalty
            if candidate > score[end] {
                score[end] = candidate
                previous[end] = start
                chosen[end] = entry
                guessed[end] = fromInitials
            }
        }

        for start in 0..<n where score[start] > -.infinity {
            // Words made of one to four whole syllables starting here.
            var frontier = [start]
            for _ in 0..<Self.maxWordSyllables {
                var next: [Int] = []
                for position in frontier where position < n {
                    for end in syllableEnds[position] where !next.contains(end) {
                        next.append(end)
                        if let row = space.keys.equalRange(piece(start, end)).first {
                            offer(space.entry(row), from: start, to: end, penalty: 0)
                        }
                    }
                }
                frontier = next
            }
            // Words given by their first letters only: less certain, so they cost extra.
            for length in 1...Self.maxWordSyllables where start + length <= n {
                let end = start + length
                guard space.startsSyllable[Int(s[end - 1])] else { break }
                // One letter alone could be almost anything, so it costs the most.
                if let row = space.initials.equalRange(piece(start, end)).first {
                    offer(
                        space.initialEntry(row), from: start, to: end,
                        penalty: length == 1 ? 8 : 2.5 * Float(length), fromInitials: true
                    )
                }
            }
            // A last word that is still being typed.
            if n - start <= Self.maxSyllableLength * Self.maxWordSyllables {
                let range = space.keys.prefixRange(piece(start, n))
                if let row = mostLikely(in: range, in: space, keep: 1).first {
                    offer(space.entry(row), from: start, to: n, penalty: 2)
                }
            }
        }

        guard score[n] > -.infinity else { return nil }
        var parts: [SentencePart] = []
        var position = n
        while position > 0 {
            let start = previous[position]
            parts.append(SentencePart(entry: chosen[position], length: position - start, fromInitials: guessed[position]))
            position = start
        }
        return (parts.reversed(), score[n])
    }

    // MARK: Reading the file

    private func u32(_ offset: Int) -> Int {
        Int(base.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    private func word(_ entry: Int) -> String {
        let start = u32(wordStarts + 4 * entry)
        let end = u32(wordStarts + 4 * (entry + 1))
        return String(decoding: UnsafeRawBufferPointer(start: base + wordBlob + start, count: end - start), as: UTF8.self)
    }

    /// Every character in the lexicon is three UTF-8 bytes.
    private func characterCount(_ entry: Int) -> Int {
        (u32(wordStarts + 4 * (entry + 1)) - u32(wordStarts + 4 * entry)) / 3
    }

    private func logProbability(_ entry: Int) -> Float {
        base.loadUnaligned(fromByteOffset: logProbabilities + 4 * entry, as: Float.self)
    }

    /// An entry's pinyin letters, run together.
    private func pinyin(_ entry: Int) -> UnsafeBufferPointer<UInt8> {
        let (start, end) = letters.keys.bounds(entry)
        return UnsafeBufferPointer(start: (base + start).assumingMemoryBound(to: UInt8.self), count: end - start)
    }

    /// The pinyin that `length` typed letters or keys stand for when they are
    /// read as this entry: the start of its pinyin, or the first letter of each
    /// syllable when the word was given by first letters.
    private func reading(of entry: Int, length: Int, fromInitials: Bool) -> String {
        let whole = pinyin(entry)
        guard fromInitials else {
            return String(decoding: UnsafeBufferPointer(rebasing: whole.prefix(length)), as: UTF8.self)
        }
        return String(decoding: syllableStarts(of: whole, count: characterCount(entry)).prefix(length).map { whole[$0] }, as: UTF8.self)
    }

    /// Where each of an entry's `count` syllables begins in its pinyin.
    private func syllableStarts(of pinyin: UnsafeBufferPointer<UInt8>, count: Int) -> [Int] {
        func split(from position: Int, remaining: Int) -> [Int]? {
            if remaining == 0 { return position == pinyin.count ? [] : nil }
            guard position < pinyin.count else { return nil }
            for length in 1...min(Self.maxSyllableLength, pinyin.count - position)
            where !letters.syllables.equalRange(UnsafeBufferPointer(rebasing: pinyin[position..<position + length])).isEmpty {
                if let rest = split(from: position + length, remaining: remaining - 1) { return [position] + rest }
            }
            return nil
        }
        return split(from: 0, remaining: count) ?? []
    }

    /// Whether the key in `row`, past the first `offset` characters, is made of
    /// exactly as many whole syllables as its word has characters left.
    private func continuesWithWholeSyllables(_ row: Int, in space: Space, after offset: Int, typedSyllables: Int) -> Bool {
        let remaining = characterCount(space.entry(row)) - typedSyllables
        guard remaining > 0 else { return false }
        let (start, end) = space.keys.bounds(row)
        let rest = UnsafeBufferPointer(
            start: (base + start + offset).assumingMemoryBound(to: UInt8.self), count: end - start - offset
        )
        // After k rounds, `reachable` holds the positions k whole syllables can end at.
        var reachable: Set<Int> = [0]
        for _ in 0..<remaining {
            var next = Set<Int>()
            for position in reachable where position < rest.count {
                for length in 1...min(Self.maxSyllableLength, rest.count - position)
                where !space.syllables.equalRange(UnsafeBufferPointer(rebasing: rest[position..<position + length])).isEmpty {
                    next.insert(position + length)
                }
            }
            reachable = next
        }
        return reachable.contains(rest.count)
    }

    /// The `keep` most probable rows in a stretch of a key table, best first.
    private func mostLikely(in range: Range<Int>, in space: Space, keep: Int) -> [Int] {
        var best: [(row: Int, score: Float)] = []
        for row in range {
            let score = logProbability(space.entry(row))
            if best.count == keep, score <= best[keep - 1].score { continue }
            var slot = best.count
            while slot > 0, best[slot - 1].score < score { slot -= 1 }
            best.insert((row, score), at: slot)
            if best.count > keep { best.removeLast() }
        }
        return best.map(\.row)
    }
}

/// One alphabet the lexicon can be searched in: its words by full spelling, by
/// first letters, and the syllables that exist in it.
private struct Space {
    /// Sorted by spelling, most frequent first within the same spelling.
    let keys: ByteTable
    /// Byte offset of the table that says which entry each row of `keys` is,
    /// or nil when the rows are the entries themselves.
    let keyEntries: Int?
    let initials: ByteTable
    let initialEntries: Int
    let syllables: ByteTable
    /// Indexed by character: whether it can begin a syllable (`i`, `u` and `v` cannot).
    let startsSyllable: [Bool]

    init(keys: ByteTable, keyEntries: Int?, initials: ByteTable, initialEntries: Int, syllables: ByteTable) {
        self.keys = keys
        self.keyEntries = keyEntries
        self.initials = initials
        self.initialEntries = initialEntries
        self.syllables = syllables
        var starts = [Bool](repeating: false, count: 256)
        for index in 0..<syllables.count {
            starts[Int(keys.base.load(fromByteOffset: syllables.bounds(index).start, as: UInt8.self))] = true
        }
        startsSyllable = starts
    }

    func entry(_ row: Int) -> Int {
        guard let keyEntries else { return row }
        return Int(keys.base.loadUnaligned(fromByteOffset: keyEntries + 4 * row, as: UInt32.self))
    }

    func initialEntry(_ row: Int) -> Int {
        Int(keys.base.loadUnaligned(fromByteOffset: initialEntries + 4 * row, as: UInt32.self))
    }
}

/// A sorted list of short ASCII strings stored back to back, searched in place.
private struct ByteTable {
    let base: UnsafeRawPointer
    /// Byte offset of the `count + 1` start positions.
    let starts: Int
    /// Byte offset of the characters.
    let blob: Int
    let count: Int

    func bounds(_ index: Int) -> (start: Int, end: Int) {
        let start = Int(base.loadUnaligned(fromByteOffset: starts + 4 * index, as: UInt32.self))
        let end = Int(base.loadUnaligned(fromByteOffset: starts + 4 * (index + 1), as: UInt32.self))
        return (blob + start, blob + end)
    }

    /// Compares an item with `probe` followed by `tail`. Negative when the item sorts first.
    private func compare(_ index: Int, _ probe: UnsafeBufferPointer<UInt8>, tail: UInt8?) -> Int {
        let (start, end) = bounds(index)
        let itemLength = end - start
        let probeLength = probe.count + (tail == nil ? 0 : 1)
        var position = 0
        while position < itemLength, position < probeLength {
            let ours = base.load(fromByteOffset: start + position, as: UInt8.self)
            let theirs = position < probe.count ? probe[position] : (tail ?? 0)
            if ours != theirs { return Int(ours) - Int(theirs) }
            position += 1
        }
        return itemLength - probeLength
    }

    private func lowerBound(_ probe: UnsafeBufferPointer<UInt8>, tail: UInt8? = nil) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if compare(middle, probe, tail: tail) < 0 {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    /// Items equal to `probe`. (0x01 sorts below every letter and digit, so
    /// `probe + 0x01` is the first thing after them.)
    func equalRange(_ probe: UnsafeBufferPointer<UInt8>) -> Range<Int> {
        lowerBound(probe)..<lowerBound(probe, tail: 0x01)
    }

    /// Items that begin with `probe`. ("{" comes after every letter and digit.)
    func prefixRange(_ probe: UnsafeBufferPointer<UInt8>) -> Range<Int> {
        lowerBound(probe)..<lowerBound(probe, tail: 0x7B)
    }
}
