import Foundation

/// The text work behind channel matching, done on bytes.
///
/// Matching compares words, so every channel name and guide listing is reduced
/// to lowercase words with the accents taken off. Foundation does that with
/// five passes and five allocations per string, and a provider hands over a
/// hundred and sixty thousand listings: tens of seconds of a launch went into
/// it. Here it is one pass over the string's own bytes.
///
/// The answers are Foundation's. What an accented or raised letter becomes is
/// asked of Foundation once per letter, and text holding anything whose
/// meaning depends on its neighbours -- a combining mark, a joiner, a script
/// the table does not cover -- still goes through Foundation whole.
enum SportsText {
    /// The long way round, and the definition of the short one.
    static func reference(_ text: String, plusIsWord: Bool = false) -> String {
        var folded = fold(text)
        if plusIsWord { folded = folded.replacingOccurrences(of: "+", with: " plus ") }
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Lowercase words separated by single spaces, accents and full-width
    /// forms folded away. `plusIsWord` reads "ESPN+" as "espn plus".
    static func normalize(_ text: String, plusIsWord: Bool = false) -> String {
        var text = text
        let fast: String?? = text.withUTF8 { source in
            // Plain text never grows, and nearly all of it is plain.
            let plain = source.allSatisfy { $0 < 0x80 && $0 != 0x2B }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: source.count * (plain ? 1 : widest) + 1) { output -> String? in
                guard let length = words(of: source, plusIsWord: plusIsWord, into: output) else { return nil }
                return String(decoding: UnsafeBufferPointer(rebasing: output[0..<length]), as: UTF8.self)
            }
        }
        return (fast ?? nil) ?? reference(text, plusIsWord: plusIsWord)
    }

    /// Whether one normalized string holds another, byte for byte.
    static func contains(_ text: String, _ phrase: String) -> Bool {
        var text = text, phrase = phrase
        return text.withUTF8 { text in phrase.withUTF8 { offset(of: $0, in: text) != nil } }
    }

    static func matches(_ phrase: [UInt8], in text: UnsafeBufferPointer<UInt8>, at start: Int) -> Bool {
        for index in 0..<phrase.count where text[start + index] != phrase[index] { return false }
        return true
    }

    static func offset(of phrase: UnsafeBufferPointer<UInt8>, in text: UnsafeBufferPointer<UInt8>, from start: Int = 0) -> Int? {
        let length = phrase.count
        guard length > 0 else { return start }
        guard length <= text.count - start else { return nil }
        // The second byte, not the first: a padded phrase starts with a space,
        // and so does every word of the text.
        let probe = length > 1 ? 1 : 0, wanted = phrase[probe]
        var index = start
        let last = text.count - length
        while index <= last {
            if text[index + probe] == wanted {
                var offset = 0
                while offset < length, text[index + offset] == phrase[offset] { offset += 1 }
                if offset == length { return index }
            }
            index += 1
        }
        return nil
    }

    // MARK: - Letters

    /// How many bytes one byte of text can become: "+" is " plus ".
    private static let widest = 6
    private static let separator: UInt8 = 0
    private static let tableEnd = 0x2C00

    /// ASCII: the lowercase letter or digit, or nothing for a separator.
    private static let ascii: [UInt8] = (0..<128).map { value in
        let byte = UInt8(value)
        switch byte {
        case 0x30...0x39, 0x61...0x7A: return byte
        case 0x41...0x5A: return byte + 0x20
        default: return separator
        }
    }

    private struct Letters: Sendable {
        /// Where each scalar's bytes are, as offset and length; `unknown` for
        /// one whose reading depends on what is around it.
        static let unknown = UInt32.max
        var places = [UInt32](repeating: unknown, count: tableEnd)
        var bytes: [UInt8] = []
        var isWord = [Bool](repeating: false, count: tableEnd)
        /// What each letter is in lowercase: itself for one with no case, and
        /// 0 for one that becomes more than one.
        var lowercase = [UInt16](repeating: 0, count: tableEnd)
    }

    private static let letters: Letters = {
        var table = Letters()
        for value in 0x80..<tableEnd {
            guard let scalar = Unicode.Scalar(UInt32(value)) else { continue }
            let category = scalar.properties.generalCategory
            let isWord = wordScalars.contains(scalar)
            table.isWord[value] = isWord
            let lowered = scalar.properties.lowercaseMapping.unicodeScalars
            if lowered.count == 1, let only = lowered.first, (0x80..<tableEnd).contains(Int(only.value)) {
                table.lowercase[value] = UInt16(only.value)
            }
            var bytes: [UInt8]
            switch category {
            // Marks, joiners and unassigned scalars are left to Foundation.
            case .nonspacingMark, .spacingMark, .enclosingMark, .format, .unassigned, .privateUse, .surrogate:
                continue
            case _ where isWord:
                bytes = []
                let folded = fold(String(Character(scalar)))
                var known = true
                for part in folded.unicodeScalars {
                    guard wordScalars.contains(part) else { bytes.append(separator); continue }
                    // A mark left over from folding could join its neighbour.
                    if part.value >= 0x80, part.properties.canonicalCombiningClass != .notReordered { known = false }
                    bytes.append(contentsOf: Array(String(Character(part)).utf8))
                }
                guard known, !bytes.isEmpty, bytes.count <= 12 else { continue }
            default:
                bytes = [separator]
            }
            table.places[value] = UInt32(table.bytes.count) << 4 | UInt32(bytes.count)
            table.bytes.append(contentsOf: bytes)
        }
        return table
    }()

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: posix).lowercased()
    }

    private static let posix = Locale(identifier: "en_US_POSIX")
    private static let wordScalars = CharacterSet.alphanumerics

    /// Writes the words and returns how many bytes they took, or nil for text
    /// only Foundation can read. The output has `widest` bytes per source byte.
    private static func words(of source: UnsafeBufferPointer<UInt8>, plusIsWord: Bool,
                              into output: UnsafeMutableBufferPointer<UInt8>) -> Int? {
        var length = 0, pending = false, index = 0
        let count = source.count
        func put(_ byte: UInt8) {
            if pending, length > 0 { output[length] = 0x20; length += 1 }
            pending = false
            output[length] = byte
            length += 1
        }
        return ascii.withUnsafeBufferPointer { ascii in
            while index < count {
                let byte = source[index]
                if byte < 0x80 {
                    index += 1
                    let letter = ascii[Int(byte)]
                    if letter != separator { put(letter); continue }
                    pending = true
                    if plusIsWord, byte == 0x2B {
                        put(0x70); put(0x6C); put(0x75); put(0x73)
                        pending = true
                    }
                    continue
                }
                guard let (scalar, width) = scalar(at: index, in: source), scalar < tableEnd else { return nil }
                let place = letters.places[scalar]
                guard place != Letters.unknown else { return nil }
                index += width
                let start = Int(place >> 4)
                for offset in start..<(start + Int(place & 15)) {
                    let byte = letters.bytes[offset]
                    if byte == separator { pending = true } else { put(byte) }
                }
            }
            return length
        }
    }

    /// The scalar starting here. Swift strings are valid UTF-8 already.
    @inline(__always)
    private static func scalar(at index: Int, in source: UnsafeBufferPointer<UInt8>) -> (value: Int, width: Int)? {
        let lead = source[index]
        func next(_ offset: Int) -> Int { Int(source[index + offset] & 0x3F) }
        if lead < 0xE0 { return (Int(lead & 0x1F) << 6 | next(1), 2) }
        if lead < 0xF0 { return (Int(lead & 0x0F) << 12 | next(1) << 6 | next(2), 3) }
        return (Int(lead & 0x07) << 18 | next(1) << 12 | next(2) << 6 | next(3), 4)
    }

    /// The words of a text as `normalize` would leave them, one at a time and
    /// without making a string of any. `scratch` is reused between calls.
    fileprivate static func forEachWord(in text: String, scratch: inout [UInt8],
                                        _ body: (UnsafeBufferPointer<UInt8>) -> Void) {
        var text = text
        let room = text.utf8.count * widest + 1
        if scratch.count < room { scratch = [UInt8](repeating: 0, count: room * 2) }
        func split(_ folded: UnsafeBufferPointer<UInt8>) {
            var start = 0
            for index in 0...folded.count where index == folded.count || folded[index] == 0x20 {
                if index > start { body(UnsafeBufferPointer(rebasing: folded[start..<index])) }
                start = index + 1
            }
        }
        let read: Bool = scratch.withUnsafeMutableBufferPointer { output in
            guard let length = text.withUTF8({ words(of: $0, plusIsWord: true, into: output) }) else { return false }
            split(UnsafeBufferPointer(rebasing: output[0..<length]))
            return true
        }
        guard !read else { return }
        var folded = reference(text, plusIsWord: true)
        folded.withUTF8(split)
    }

    fileprivate static func wordScalar(at index: Int, in source: UnsafeBufferPointer<UInt8>) -> (isWord: Bool, width: Int) {
        guard let (value, width) = scalar(at: index, in: source) else { return (false, 1) }
        if value < tableEnd { return (letters.isWord[value], width) }
        guard let scalar = Unicode.Scalar(UInt32(value)) else { return (false, width) }
        return (wordScalars.contains(scalar), width)
    }

    /// Whether a text has a letter `lowercase` does not answer for. Copying
    /// every accented text in lowercase cost more than reading it. Chinese,
    /// Japanese, Korean and emoji have no case; anything else past the table
    /// is lowercased whole to be sure.
    fileprivate static func needsLowercasing(_ source: UnsafeBufferPointer<UInt8>) -> Bool {
        letters.lowercase.withUnsafeBufferPointer { lowercase in
            var index = 0
            while index < source.count {
                guard source[index] >= 0x80 else { index += 1; continue }
                guard let (value, width) = scalar(at: index, in: source) else { return true }
                index += width
                if value < tableEnd {
                    guard lowercase[value] != 0 else { return true }
                } else {
                    switch value {
                    case 0x3000...0x9FFF, 0xAC00...0xD7A3, 0x1F000...0x1FAFF: continue
                    default: return true
                    }
                }
            }
            return false
        }
    }

    /// The letter starting here in lowercase, as its bytes; nil where it is
    /// one already. Only for text `needsLowercasing` has passed.
    fileprivate static func lowercase(at index: Int, in source: UnsafeBufferPointer<UInt8>) -> (bytes: (UInt8, UInt8, UInt8), width: Int)? {
        guard let (value, _) = scalar(at: index, in: source), value < tableEnd else { return nil }
        let lowered = Int(letters.lowercase[value])
        guard lowered != value, lowered != 0 else { return nil }
        func low(_ shift: Int) -> UInt8 { 0x80 | UInt8((lowered >> shift) & 0x3F) }
        return lowered < 0x800 ? ((0xC0 | UInt8(lowered >> 6), low(0), 0), 2)
            : ((0xE0 | UInt8(lowered >> 12), low(6), low(0)), 3)
    }

    /// Text whose letters may be written in pieces, which only a comparison
    /// that understands them can read.
    fileprivate static func hasCombiningMarks(_ source: UnsafeBufferPointer<UInt8>) -> Bool {
        source.contains { $0 == 0xCC || $0 == 0xCD }
    }
}

/// Finds the few words a slate's teams start with, in text of any length.
///
/// A guide holds millions of words and a slate asks after a few hundred, so
/// each word is looked up from its bytes where it lies. Making a string of
/// every word, to look nearly all of them up in vain, was most of the cost.
struct SportsWordFinder: Sendable {
    let count: Int
    private let words: [[UInt8]]
    private var slots: [Int32]
    private let mask: Int

    init(_ words: [String]) {
        self.words = words.map { Array($0.utf8) }
        count = words.count
        var size = 64
        while size < words.count * 4 { size *= 2 }
        slots = [Int32](repeating: -1, count: size)
        mask = size - 1
        for (offset, word) in self.words.enumerated() {
            var slot = word.withUnsafeBufferPointer(Self.hash) & mask
            while slots[slot] >= 0 { slot = (slot + 1) & mask }
            slots[slot] = Int32(offset)
        }
    }

    /// Marks each of the words this text holds.
    func mark(_ text: String, in found: inout [Bool], scratch: inout [UInt8]) {
        SportsText.forEachWord(in: text, scratch: &scratch) { bytes in
            var slot = Self.hash(bytes) & mask
            while slots[slot] >= 0 {
                let known = Int(slots[slot])
                if words[known].count == bytes.count, words[known].elementsEqual(bytes) { found[known] = true; return }
                slot = (slot + 1) & mask
            }
        }
    }

    private static func hash(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var value: UInt32 = 2_166_136_261
        for byte in bytes { value = (value ^ UInt32(byte)) &* 16_777_619 }
        return Int((value ^ (value >> 15)) >> 1)
    }
}

/// A term of more than one word, and the words it is made of.
///
/// Checking the words first is what stops a several-thousand-character scan
/// happening for every team name of every league on every channel.
struct SportsPhrase: Sendable {
    let text: String
    let words: [String]

    init(_ text: String) {
        self.text = text
        words = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

/// Which of several groups of terms a text names, found by reading the text
/// once however many terms there are.
///
/// Deciding which sports a channel may carry asked thirteen leagues in turn
/// whether any of their terms -- a thousand of them for football clubs alone
/// -- was in a day of listings. Every term is followed at once here instead.
struct SportsTermScanner: Sendable {
    /// One league's terms, by how a text has to hold them.
    struct Group: Sendable {
        /// Only as a whole word.
        var words: Set<String> = []
        /// As a whole word, or inside another where the text is short.
        var looseWords: Set<String> = []
        /// Anywhere at all.
        var anywhere: Set<String> = []
        /// Anywhere, as long as each word of it is also a word of the text.
        var phrases: [SportsPhrase] = []
    }

    private struct Term: Sendable {
        var length = 0
        var word: UInt32 = 0
        var short: UInt32 = 0
        var anywhere: UInt32 = 0
        var phrases: [Int] = []
        var part = -1
    }

    /// A term as it is met in a text. Plain numbers: a `Term` holds an array,
    /// and every letter that reached one counted a reference to it, which
    /// several cores reading at once had to take in turns.
    private struct Mark: Sendable {
        let length: Int32
        let part: Int32
        let word: UInt32
        let short: UInt32
        let anywhere: UInt32
        let hasPhrases: Bool
    }

    private let everything: UInt32
    private var terms: [Term] = []
    private var marks: [Mark] = []
    private var phrases: [(groups: UInt32, parts: [Int])] = []
    private var partCount = 0
    /// The bytes any term uses, numbered from 1; every other byte is 0.
    private var classes = [UInt8](repeating: 0, count: 256)
    private var classCount = 1
    private var next: [UInt16] = []
    /// Where a state's own terms are listed, ending in -1; -1 for none.
    private var outputs: [Int32] = []
    private var outputTerms: [Int32] = []

    init(_ groups: [Group]) {
        everything = groups.count >= 32 ? .max : (1 << UInt32(groups.count)) - 1
        var known: [String: Int] = [:]
        func term(_ text: String) -> Int {
            if let index = known[text] { return index }
            known[text] = terms.count
            terms.append(Term(length: text.utf8.count))
            return terms.count - 1
        }
        var knownPhrases: [String: Int] = [:]
        for (offset, group) in groups.enumerated() {
            let bit: UInt32 = 1 << UInt32(offset)
            for word in group.words where !word.isEmpty { let id = term(word); terms[id].word |= bit }
            for word in group.looseWords where !word.isEmpty {
                let id = term(word)
                terms[id].word |= bit
                if word.count <= 3 { terms[id].anywhere |= bit } else { terms[id].short |= bit }
            }
            for text in group.anywhere where !text.isEmpty { let id = term(text); terms[id].anywhere |= bit }
            for phrase in group.phrases where !phrase.text.isEmpty {
                if let index = knownPhrases[phrase.text] { phrases[index].groups |= bit; continue }
                let parts = phrase.words.map { word -> Int in
                    let id = term(word)
                    if terms[id].part < 0 { terms[id].part = partCount; partCount += 1 }
                    return terms[id].part
                }
                knownPhrases[phrase.text] = phrases.count
                let id = term(phrase.text)
                terms[id].phrases.append(phrases.count)
                phrases.append((bit, parts))
            }
        }
        marks = terms.map {
            Mark(length: Int32($0.length), part: Int32($0.part), word: $0.word, short: $0.short,
                 anywhere: $0.anywhere, hasPhrases: !$0.phrases.isEmpty)
        }
        build(known)
    }

    /// The usual automaton for many words at once: a tree of the terms, with
    /// each missing branch pointing at the longest ending that is also a start.
    private mutating func build(_ known: [String: Int]) {
        for text in known.keys {
            for byte in text.utf8 where classes[Int(byte)] == 0 {
                classes[Int(byte)] = UInt8(classCount)
                classCount += 1
            }
        }
        // Text is read as it comes; its capitals are the same letters.
        for upper in 0x41...0x5A { classes[upper] = classes[upper + 0x20] }
        var own: [[Int32]] = [[]]
        next = [UInt16](repeating: 0, count: classCount)
        for (text, id) in known {
            var state = 0
            for byte in text.utf8 {
                let slot = state * classCount + Int(classes[Int(byte)])
                if next[slot] == 0 {
                    precondition(own.count < Int(UInt16.max), "Too many terms for one scanner")
                    next[slot] = UInt16(own.count)
                    own.append([])
                    next.append(contentsOf: repeatElement(0, count: classCount))
                }
                state = Int(next[slot])
            }
            own[state].append(Int32(id))
        }
        var fallback = [Int](repeating: 0, count: own.count)
        var queue = (0..<classCount).map { Int(next[$0]) }.filter { $0 != 0 }
        var head = 0
        while head < queue.count {
            let state = queue[head]
            head += 1
            own[state].append(contentsOf: own[fallback[state]])
            for slot in 0..<classCount {
                let child = Int(next[state * classCount + slot])
                let other = next[fallback[state] * classCount + slot]
                if child == 0 {
                    next[state * classCount + slot] = other
                } else {
                    fallback[child] = Int(other)
                    queue.append(child)
                }
            }
        }
        outputs = own.map { found in
            guard !found.isEmpty else { return -1 }
            let start = Int32(outputTerms.count)
            outputTerms.append(contentsOf: found)
            outputTerms.append(-1)
            return start
        }
    }

    /// The groups named in these pieces, read as one text with a space between
    /// each. `scannable` is `SportsMatchText`'s: whether a longer word counts
    /// when it is only part of another. Nil when the text needs reading the
    /// slow way.
    func groups(in pieces: some Sequence<String>, scannable: Bool) -> UInt32? {
        let reading: Reading? = next.withUnsafeBufferPointer { next in outputs.withUnsafeBufferPointer { outputs in
            outputTerms.withUnsafeBufferPointer { outputTerms in classes.withUnsafeBufferPointer { classes in
            marks.withUnsafeBufferPointer { marks in
                var reading = Reading(next: next, outputs: outputs, outputTerms: outputTerms, classes: classes, marks: marks,
                                      classCount: classCount, scannable: scannable, partCount: partCount)
                var isFirst = true
                for piece in pieces {
                    if !isFirst { reading.space() }
                    isFirst = false
                    var piece = piece
                    let plain = piece.withUTF8 { $0.allSatisfy { $0 < 0x80 } }
                    if !plain {
                        if piece.withUTF8(SportsText.needsLowercasing) { piece = piece.lowercased() }
                        if piece.withUTF8(SportsText.hasCombiningMarks) { return nil }
                    }
                    piece.withUTF8 { reading.read($0) }
                    if reading.found == everything { break }
                }
                reading.endWord()
                return reading
            } } }
        } }
        guard let reading else { return nil }
        var found = reading.found
        for term in reading.seenPhrases {
            for id in terms[term].phrases where phrases[id].parts.allSatisfy({ reading.parts[$0] }) {
                found |= phrases[id].groups
            }
        }
        return found
    }

    /// One text being followed. It owns what it changes: as variables shared
    /// between closures, each letter paid for a check that nothing else was
    /// changing them.
    private struct Reading {
        let next: UnsafeBufferPointer<UInt16>
        let outputs: UnsafeBufferPointer<Int32>
        let outputTerms: UnsafeBufferPointer<Int32>
        let classes: UnsafeBufferPointer<UInt8>
        let marks: UnsafeBufferPointer<Mark>
        let classCount: Int
        let scannable: Bool
        var found: UInt32 = 0
        var state = 0
        var wordLength = 0
        var seenPhrases: [Int] = []
        var parts: [Bool]

        init(next: UnsafeBufferPointer<UInt16>, outputs: UnsafeBufferPointer<Int32>, outputTerms: UnsafeBufferPointer<Int32>,
             classes: UnsafeBufferPointer<UInt8>, marks: UnsafeBufferPointer<Mark>, classCount: Int, scannable: Bool, partCount: Int) {
            self.next = next
            self.outputs = outputs
            self.outputTerms = outputTerms
            self.classes = classes
            self.marks = marks
            self.classCount = classCount
            self.scannable = scannable
            parts = [Bool](repeating: false, count: partCount)
        }

        mutating func space() {
            endWord()
            step(0x20)
        }

        mutating func endWord() {
            guard wordLength > 0 else { return }
            let length = wordLength
            wordLength = 0
            var at = Int(outputs[state])
            guard at >= 0 else { return }
            while outputTerms[at] >= 0 {
                let mark = marks[Int(outputTerms[at])]
                if Int(mark.length) == length {
                    found |= mark.word
                    if mark.part >= 0 { parts[Int(mark.part)] = true }
                }
                at += 1
            }
        }

        @inline(__always)
        private mutating func step(_ byte: UInt8) {
            state = Int(next[state * classCount + Int(classes[Int(byte)])])
            let at = Int(outputs[state])
            if at >= 0 { meet(at) }
        }

        private mutating func meet(_ first: Int) {
            var at = first
            while outputTerms[at] >= 0 {
                let term = Int(outputTerms[at]), mark = marks[term]
                found |= mark.anywhere
                if scannable { found |= mark.short }
                if mark.hasPhrases { seenPhrases.append(term) }
                at += 1
            }
        }

        mutating func read(_ source: UnsafeBufferPointer<UInt8>) {
            var index = 0
            while index < source.count {
                let byte = source[index]
                if byte < 0x80 {
                    let lower = byte | 0x20
                    if (0x61...0x7A).contains(lower) || (0x30...0x39).contains(byte) {
                        wordLength += 1
                    } else { endWord() }
                    step(byte)
                    index += 1
                } else {
                    let (isWord, width) = SportsText.wordScalar(at: index, in: source)
                    if let (bytes, lowered) = SportsText.lowercase(at: index, in: source) {
                        // A letter with a capital is always part of a word, or
                        // neither of its forms is.
                        if isWord { wordLength += lowered } else { endWord() }
                        step(bytes.0)
                        step(bytes.1)
                        if lowered == 3 { step(bytes.2) }
                    } else {
                        if isWord { wordLength += width } else { endWord() }
                        for offset in 0..<width { step(source[index + offset]) }
                    }
                    index += width
                }
            }
        }
    }
}
