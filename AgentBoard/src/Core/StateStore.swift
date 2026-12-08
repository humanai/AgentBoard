import Foundation

@MainActor
final class StateStore {
    private struct Entry {
        let item: TaskItem
        let insertionOrder: Int
    }

    private var entries: [TaskKey: Entry] = [:]
    private var nextInsertionOrder = 0
    private var subscriptions: [UUID: AsyncStream<[TaskItem]>.Continuation] = [:]

    deinit {
        for subscription in subscriptions.values {
            subscription.finish()
        }
    }

    func item(for key: TaskKey) -> TaskItem? {
        entries[key]?.item
    }

    func upsert(_ item: TaskItem) {
        let previous = entries[item.id]
        guard previous?.item != item else { return }

        let insertionOrder: Int
        if let previous {
            insertionOrder = previous.insertionOrder
        } else {
            insertionOrder = nextInsertionOrder
            nextInsertionOrder += 1
        }

        entries[item.id] = Entry(item: item, insertionOrder: insertionOrder)
        notifySubscribers()
    }

    func remove(_ key: TaskKey) {
        guard entries.removeValue(forKey: key) != nil else { return }
        notifySubscribers()
    }

    var orderedItems: [TaskItem] {
        entries.values.sorted { left, right in
            let leftGroup = Self.sortGroup(for: left.item.state)
            let rightGroup = Self.sortGroup(for: right.item.state)
            if leftGroup != rightGroup { return leftGroup < rightGroup }

            if left.item.state.pendingKind != nil {
                let leftWait = left.item.waitingSince ?? left.item.observedAt
                let rightWait = right.item.waitingSince ?? right.item.observedAt
                if leftWait != rightWait { return leftWait < rightWait }
            }
            if left.item.state.isTerminal {
                let leftEnd = left.item.endedAt ?? left.item.observedAt
                let rightEnd = right.item.endedAt ?? right.item.observedAt
                if leftEnd != rightEnd { return leftEnd > rightEnd }
            }
            return left.insertionOrder < right.insertionOrder
        }.map(\.item)
    }

    func snapshots() -> AsyncStream<[TaskItem]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: [TaskItem].self, bufferingPolicy: .bufferingNewest(1)
        )
        subscriptions[id] = continuation
        continuation.yield(orderedItems)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in
                self?.subscriptions.removeValue(forKey: id)
            }
        }
        return stream
    }

    private func notifySubscribers() {
        guard !subscriptions.isEmpty else { return }
        let items = orderedItems
        for subscription in subscriptions.values {
            subscription.yield(items)
        }
    }

    private static func sortGroup(for state: TaskState) -> Int {
        switch state {
        case .waitingApproval, .waitingAnswer: 0
        case .running: 1
        case .unknown: 2
        case .completed, .failed, .cancelled: 3
        }
    }
}
