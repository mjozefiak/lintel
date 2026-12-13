/// The seating of carried names over a new speaker plan (spec `2026-11-25-meeting-speaker-names`, Edge Cases,
/// "Ponowna finalizacja"): one exact algorithm for every plan size. `matchCarried` builds the table of shared
/// segments and reads the result back; `WeightedAssignment` is the solver.
extension MeetingsStore {
    /// Which carried speaker each new one stands for (`names`: new index to carried index, one to one) and the new
    /// speaker that gets "To ja" (`owner`). The matching is joint: an edge exists only where the two share at least
    /// one segment, and at most one carried speaker takes a new one. It maximises, in this order, the number of
    /// user names kept, keeping "To ja", and the total shared segments, so a name wins over the flag when only one
    /// of them can stay, and neither is lost while a seat exists. Rows (the carried decisions, in index order) and
    /// columns (the new speakers, in index order) are visited sorted, so the same input always gives the same
    /// result whatever order `candidates` came in; among seatings of equal weight the solver's own scan order
    /// decides, deterministically but not necessarily toward the lowest indexes. A speaker with only refused names
    /// is not a decision: it needs no seat, and `carryNames` joins its names onto its best match after the
    /// seating.
    static func matchCarried(
        _ carried: [CarriedName], candidates: [[(new: Int, count: Int)]], newSpeakerCount: Int
    ) -> (names: [Int: Int], owner: Int?) {
        let flag = carried.indices.first { carried[$0].keepsSelf }
        let decisions = carried.indices.filter { carried[$0].keepsName || $0 == flag }
        guard !decisions.isEmpty, newSpeakerCount > 0 else { return ([:], nil) }
        // Rows are the decisions' positions and columns the new speakers' indexes: one kind of index in here,
        // carried indexes only on return. A repeated column keeps its best count, as one edge among alternatives.
        var shared = [[Int]](repeating: [Int](repeating: 0, count: newSpeakerCount), count: decisions.count)
        for (position, old) in decisions.enumerated() {
            for edge in candidates[old] where edge.new >= 0 && edge.new < newSpeakerCount && edge.count > 0 {
                shared[position][edge.new] = max(shared[position][edge.new], edge.count)
            }
        }
        // The unit `T` is one more than every shared segment in the table, so a seating's shared total is at most
        // `T - 1`, and a seating's weight is `2·T` per name kept plus `T` for "To ja" plus the shared total. One
        // name kept outweighs losing both the flag and every shared segment (`T + (T - 1) < 2·T`), so the maximum
        // weight keeps the most names; among those, `T` for the flag outweighs any shared difference (at most
        // `T - 1`), so the flag decides next and the shared segments last. A cell the two do not share is
        // forbidden, not weight 0: its cost `4·T·rows + 1` is more than any one seating can weigh (at most one edge
        // per row, so `2·T·rows + 2·T - 1 < 4·T·rows + 1`), so a seating that takes one weighs less than the
        // all-unmatched seating's 0 and is never chosen. Every count is a number of segments and the table's counts
        // sum to at most the meeting's segments, so `T` is at most that plus one and the solver's values stay far
        // below `Int.max` (a meeting would need on the order of 10^15 segments to overflow); no arithmetic can trap.
        let unit = shared.reduce(0) { $0 + $1.reduce(0, +) } + 1
        let forbidden = 4 * unit * decisions.count + 1
        var cost = [[Int]](
            repeating: [Int](repeating: forbidden, count: newSpeakerCount + decisions.count),
            count: decisions.count)
        for (position, old) in decisions.enumerated() {
            let bonus =
                (carried[old].keepsName ? 2 * unit : 0) + (old == flag ? unit : 0)
            for column in 0..<newSpeakerCount where shared[position][column] > 0 {
                cost[position][column] = -(bonus + shared[position][column])
            }
            // The row's own unmatched seat, weight 0: only this row may take it, so a perfect seating always
            // exists and a decision without a shared segment is dropped, never parked on a stray voice.
            cost[position][newSpeakerCount + position] = 0
        }
        let seats = WeightedAssignment.columns(forRows: cost)
        var names: [Int: Int] = [:]
        for (position, column) in seats.enumerated() where column >= 0 && column < newSpeakerCount {
            names[column] = decisions[position]
        }
        return (names, flag.flatMap { old in names.first { $0.value == old }?.key })
    }
}

/// The Hungarian algorithm with potentials: the minimum-cost seating of every row on its own column, in
/// `O(rows² · columns)` time and `O(rows · columns)` space, for any number of rows. `cost` holds at least as many
/// columns as rows and the caller gives every row a column of its own, so a perfect seating exists and the
/// augmenting search always finds a free column. Rows and columns are scanned in ascending order, which settles
/// equal-cost seatings the same way every run.
private enum WeightedAssignment {
    /// The column each row sits on, in row order.
    static func columns(forRows cost: [[Int]]) -> [Int] {
        let rows = cost.count
        guard rows > 0 else { return [] }
        let columns = cost[0].count
        guard columns >= rows else { return [] }
        // One-based, like the classical formulation: index 0 of each axis is the virtual free one the augmenting
        // path grows from.
        let unreachable = Int.max / 4
        var rowPotential = [Int](repeating: 0, count: rows + 1)
        var columnPotential = [Int](repeating: 0, count: columns + 1)
        var rowOfColumn = [Int](repeating: 0, count: columns + 1)
        var reachedColumn = [Int](repeating: 0, count: columns + 1)
        for row in 1...rows {
            rowOfColumn[0] = row
            var column = 0
            var least = [Int](repeating: unreachable, count: columns + 1)
            var visited = [Bool](repeating: false, count: columns + 1)
            var next = 0
            repeat {
                visited[column] = true
                let seated = rowOfColumn[column]
                var delta = unreachable
                for candidate in 1...columns where !visited[candidate] {
                    let current =
                        cost[seated - 1][candidate - 1] - rowPotential[seated] - columnPotential[candidate]
                    if current < least[candidate] {
                        least[candidate] = current
                        reachedColumn[candidate] = column
                    }
                    if least[candidate] < delta {
                        delta = least[candidate]
                        next = candidate
                    }
                }
                // Every cell is finite, so a free column is always reached; the guard only keeps a damaged table
                // from spinning (an empty answer leaves every row unmatched).
                guard delta < unreachable else { return [] }
                for index in 0...columns {
                    if visited[index] {
                        rowPotential[rowOfColumn[index]] += delta
                        columnPotential[index] -= delta
                    } else {
                        least[index] -= delta
                    }
                }
                column = next
            } while rowOfColumn[column] != 0
            repeat {
                let previous = reachedColumn[column]
                rowOfColumn[column] = rowOfColumn[previous]
                column = previous
            } while column != 0
        }
        var columnOfRow = [Int](repeating: 0, count: rows)
        for column in 1...columns {
            let row = rowOfColumn[column]
            if row > 0 { columnOfRow[row - 1] = column - 1 }
        }
        return columnOfRow
    }
}
