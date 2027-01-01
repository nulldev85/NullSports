import Foundation

/// The same question asked of a great many things, shared between cores.
///
/// Every answer must depend on its own item alone. They come back in the
/// items' order, so nothing downstream can tell how the work was shared.
enum ConcurrentWork {
    /// Enough to matter, and short of every core: the screen needs one.
    private static let workers = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 1))

    /// Stops, throwing, when the task asking is cancelled.
    static func map<Item: Sendable, Answer: Sendable>(
        _ items: [Item], atLeast smallest: Int = 1, _ answer: @escaping @Sendable (Item) -> Answer
    ) async throws -> [Answer] {
        try Task.checkCancellation()
        // More pieces than workers, so one slow stretch does not hold up the rest.
        let size = max(smallest, items.count / (workers * 4) + 1)
        guard workers > 1, items.count > size else {
            return try items.map { try Task.checkCancellation(); return answer($0) }
        }
        let pieces = stride(from: 0, to: items.count, by: size).map { $0..<min($0 + size, items.count) }
        return try await withThrowingTaskGroup(of: (Int, [Answer]).self) { group in
            var answers = [[Answer]](repeating: [], count: pieces.count)
            var next = 0
            func start() {
                guard next < pieces.count else { return }
                let index = next, piece = pieces[next]
                next += 1
                group.addTask {
                    (index, try items[piece].map { try Task.checkCancellation(); return answer($0) })
                }
            }
            for _ in 0..<workers { start() }
            while let (index, found) = try await group.next() {
                answers[index] = found
                start()
            }
            return answers.flatMap { $0 }
        }
    }
}

/// Answers worked out once and shared by everything asking at the same time.
final class SharedAnswers<Key: Hashable & Sendable, Answer: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [Key: Answer]

    init(_ known: [Key: Answer] = [:]) { self.known = known }

    /// Two that ask together may both work it out, and get the same answer:
    /// that costs less than one holding up everything else.
    func answer(for key: Key, _ work: () -> Answer) -> Answer {
        if let found = value(key) { return found }
        let answer = work()
        lock.lock()
        defer { lock.unlock() }
        known[key] = answer
        return answer
    }

    private func value(_ key: Key) -> Answer? {
        lock.lock()
        defer { lock.unlock() }
        return known[key]
    }
}
