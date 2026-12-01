/// A Fenwick tree over element heights: prefix sums, point updates and offset lookups in O(log n).
public struct CanvasPrefixSums: Sendable {
    private var values: [Double]
    private var tree: [Double]

    public init(_ values: [Double]) {
        self.values = values
        tree = [0] + values
        for index in tree.indices.dropFirst() {
            let parent = index + (index & -index)
            if parent < tree.count { tree[parent] += tree[index] }
        }
    }

    public var count: Int { values.count }
    public var total: Double { sum(upTo: values.count) }

    public func value(_ index: Int) -> Double { values[index] }

    public mutating func set(_ index: Int, _ value: Double) {
        let delta = value - values[index]
        values[index] = value
        var node = index + 1
        while node < tree.count {
            tree[node] += delta
            node += node & -node
        }
    }

    /// The sum of the values before `index`.
    public func sum(upTo index: Int) -> Double {
        var result = 0.0
        var node = index
        while node > 0 {
            result += tree[node]
            node -= node & -node
        }
        return result
    }

    /// The index of the value whose span holds `offset`; 0 below the start and `count` past the end.
    public func index(atOffset offset: Double) -> Int {
        var position = 0
        var remaining = offset
        var step = 1
        while step * 2 < tree.count { step *= 2 }
        while step > 0 {
            if position + step < tree.count, tree[position + step] <= remaining {
                position += step
                remaining -= tree[position]
            }
            step /= 2
        }
        return position
    }
}
