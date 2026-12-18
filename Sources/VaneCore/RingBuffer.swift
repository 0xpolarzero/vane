import Foundation

/// A fixed-capacity, contiguous, zero-allocation circular buffer.
///
/// Storage is allocated exactly once at initialization. Appending new values
/// overwrites the oldest entry in O(1) time without shifting elements or
/// performing per-tick heap allocations (as long as the buffer is uniquely
/// referenced during mutation).
public struct RingBuffer<Element: Sendable>: Sendable {
    @usableFromInline internal var storage: ContiguousArray<Element>
    @usableFromInline internal var writeIndex: Int = 0
    @usableFromInline internal var _count: Int = 0
    public let capacity: Int

    @inlinable
    public var count: Int { _count }

    @inlinable
    public var isEmpty: Bool { _count == 0 }

    @inlinable
    public var isFull: Bool { _count == capacity }

    public init(capacity: Int, repeating defaultValue: Element) {
        precondition(capacity > 0, "RingBuffer capacity must be > 0")
        self.capacity = capacity
        self.storage = ContiguousArray(repeating: defaultValue, count: capacity)
    }

    public init(capacity: Int) where Element: Numeric {
        self.init(capacity: capacity, repeating: .zero)
    }

    /// Appends a value in O(1) time without heap allocation or array shifting.
    @inlinable
    public mutating func append(_ value: Element) {
        storage[writeIndex] = value
        writeIndex &+= 1
        if writeIndex == capacity {
            writeIndex = 0
        }
        if _count < capacity {
            _count &+= 1
        }
    }

    /// Clears logical contents while retaining backing storage capacity.
    @inlinable
    public mutating func reset() {
        writeIndex = 0
        _count = 0
    }

    /// Returns the element at logical chronological index `0..<count` (oldest to newest).
    @inlinable
    public subscript(index: Int) -> Element {
        precondition(index >= 0 && index < count, "RingBuffer index out of bounds")
        let start = count < capacity ? 0 : writeIndex
        var physical = start &+ index
        if physical >= capacity {
            physical &-= capacity
        }
        return storage[physical]
    }

    /// Most recently appended element, or `nil` when empty.
    @inlinable
    public var latest: Element? {
        guard count > 0 else { return nil }
        let idx = writeIndex == 0 ? capacity &- 1 : writeIndex &- 1
        return storage[idx]
    }

    /// Oldest retained element, or `nil` when empty.
    @inlinable
    public var oldest: Element? {
        guard count > 0 else { return nil }
        return self[0]
    }

    /// Iterates elements in chronological order (oldest to newest) with zero allocations.
    @inlinable
    public func forEach(_ body: (Element) throws -> Void) rethrows {
        guard count > 0 else { return }
        if count < capacity {
            for i in 0..<count {
                try body(storage[i])
            }
        } else {
            for i in writeIndex..<capacity {
                try body(storage[i])
            }
            for i in 0..<writeIndex {
                try body(storage[i])
            }
        }
    }

    /// Iterates elements in chronological order along with their logical index `0..<count`.
    @inlinable
    public func forEachIndexed(_ body: (Int, Element) throws -> Void) rethrows {
        guard count > 0 else { return }
        var logical = 0
        if count < capacity {
            for i in 0..<count {
                try body(logical, storage[i])
                logical &+= 1
            }
        } else {
            for i in writeIndex..<capacity {
                try body(logical, storage[i])
                logical &+= 1
            }
            for i in 0..<writeIndex {
                try body(logical, storage[i])
                logical &+= 1
            }
        }
    }

    /// Copies chronological values into a caller-owned reusable buffer without reallocating
    /// when `destination` already has capacity `>= count`.
    @inlinable
    public func copyValues(into destination: inout [Element]) {
        destination.removeAll(keepingCapacity: true)
        if destination.capacity < count {
            destination.reserveCapacity(count)
        }
        forEach { destination.append($0) }
    }

    /// Returns a newly allocated chronological array copy. Avoid calling on hot ticks.
    public func toArray() -> [Element] {
        var result: [Element] = []
        result.reserveCapacity(count)
        forEach { result.append($0) }
        return result
    }
}

extension RingBuffer where Element: Comparable {
    @inlinable
    public var minValue: Element? {
        guard count > 0 else { return nil }
        var best = self[0]
        forEach { if $0 < best { best = $0 } }
        return best
    }

    @inlinable
    public var maxValue: Element? {
        guard count > 0 else { return nil }
        var best = self[0]
        forEach { if $0 > best { best = $0 } }
        return best
    }
}

extension RingBuffer: Equatable where Element: Equatable {
    public static func == (lhs: RingBuffer<Element>, rhs: RingBuffer<Element>) -> Bool {
        guard lhs.capacity == rhs.capacity && lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            if lhs[i] != rhs[i] {
                return false
            }
        }
        return true
    }
}
