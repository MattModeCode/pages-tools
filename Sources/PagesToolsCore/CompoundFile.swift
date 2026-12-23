import Foundation

/// Writes the OLE compound file format, which Word uses for embedded objects and for protected documents.
struct CompoundFile {
    indirect enum Node {
        case stream(String, Data)
        case storage(String, [Node])
        var name: String { switch self { case .stream(let n, _), .storage(let n, _): n } }
    }

    private static let free = 0xffff_ffff, end = 0xffff_fffe, fatMark = 0xffff_fffd, difatMark = 0xffff_fffc

    static func data(root nodes: [Node], classID: Data = Data(count: 16)) -> Data {
        struct Entry { var name: String; var type: Int; var left = CompoundFile.free, right = CompoundFile.free, child = CompoundFile.free, start = 0, size = 0; var clsid = Data(count: 16) }
        var entries = [Entry(name: "Root Entry", type: 5, start: end, clsid: classID)]
        var fat: [Int] = [], sectors = Data(), miniFat: [Int] = [], mini = Data()

        func store(_ data: Data) -> Int {
            guard !data.isEmpty else { return end }
            let first = fat.count, count = (data.count + 511) / 512
            sectors.append(data); sectors.append(Data(count: count * 512 - data.count))
            for i in 0..<count { fat.append(i == count - 1 ? end : first + i + 1) }
            return first
        }
        func add(_ nodes: [Node], to parent: Int) {
            // Directory order is by length, then by uppercase name; siblings form a balanced tree.
            let sorted = nodes.sorted { a, b in
                let x = Array(a.name.uppercased().utf16), y = Array(b.name.uppercased().utf16)
                return x.count != y.count ? x.count < y.count : x.lexicographicallyPrecedes(y)
            }
            let base = entries.count
            for node in sorted {
                switch node {
                case .storage(let name, _): entries.append(Entry(name: name, type: 1))
                case .stream(let name, let data):
                    var entry = Entry(name: name, type: 2, start: end, size: data.count)
                    if data.count >= 4096 { entry.start = store(data) } else if !data.isEmpty {
                        entry.start = miniFat.count
                        let count = (data.count + 63) / 64
                        for i in 0..<count { miniFat.append(i == count - 1 ? end : entry.start + i + 1) }
                        mini.append(data); mini.append(Data(count: count * 64 - data.count))
                    }
                    entries.append(entry)
                }
            }
            func tree(_ range: Range<Int>) -> Int {
                guard !range.isEmpty else { return free }
                let middle = (range.lowerBound + range.upperBound) / 2
                entries[middle].left = tree(range.lowerBound..<middle)
                entries[middle].right = tree(middle + 1..<range.upperBound)
                return middle
            }
            entries[parent].child = tree(base..<base + sorted.count)
            for (i, node) in sorted.enumerated() { if case .storage(_, let children) = node { add(children, to: base + i) } }
        }
        add(nodes, to: 0)

        entries[0].size = mini.count
        entries[0].start = store(mini)
        func table(_ values: [Int], padTo count: Int) -> Data {
            var out = Data()
            for v in values { out.put32(v) }
            while out.count % count != 0 { out.put32(free) }
            return out
        }
        let miniFatStart = miniFat.isEmpty ? end : store(table(miniFat, padTo: 512)), miniFatCount = (miniFat.count + 127) / 128

        var directory = Data()
        for entry in entries {
            var name = Data()
            for unit in entry.name.utf16 { name.put16(Int(unit)) }
            directory.append(name); directory.append(Data(count: 64 - name.count))
            directory.put16(name.count + 2)
            directory.append(UInt8(entry.type)); directory.append(1)
            directory.put32(entry.left); directory.put32(entry.right); directory.put32(entry.child)
            directory.append(entry.clsid)
            directory.append(Data(count: 20))
            directory.put32(entry.start); directory.put32(entry.size); directory.put32(0)
        }
        while directory.count % 512 != 0 {
            directory.append(Data(count: 68)); directory.put32(free); directory.put32(free); directory.put32(free); directory.append(Data(count: 48))
        }
        let directoryStart = store(directory)

        // The allocation table has to describe its own sectors too, so grow until it fits.
        let used = fat.count
        var fatCount = 0, difatCount = 0
        while true {
            let total = used + fatCount + difatCount
            let needFat = (total + 127) / 128, needDifat = max(0, (needFat - 109 + 126) / 127)
            if needFat == fatCount, needDifat == difatCount { break }
            fatCount = needFat; difatCount = needDifat
        }
        fat += Array(repeating: fatMark, count: fatCount) + Array(repeating: difatMark, count: difatCount)
        sectors.append(table(fat, padTo: 512))
        let fatSectors = Array(used..<used + fatCount)
        let overflow = Array(fatSectors.dropFirst(109))
        for i in 0..<difatCount {
            let slice = Array(overflow.dropFirst(i * 127).prefix(127))
            var sector = Data()
            for v in slice { sector.put32(v) }
            for _ in slice.count..<127 { sector.put32(free) }
            sector.put32(i == difatCount - 1 ? end : used + fatCount + i + 1)
            sectors.append(sector)
        }

        var header = Data([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]) + Data(count: 16)
        header.put16(0x3e); header.put16(3); header.put16(0xfffe); header.put16(9); header.put16(6)
        header.append(Data(count: 6)); header.put32(0); header.put32(fatCount); header.put32(directoryStart); header.put32(0); header.put32(4096)
        header.put32(miniFatStart); header.put32(miniFatCount)
        header.put32(difatCount == 0 ? end : used + fatCount); header.put32(difatCount)
        for i in 0..<109 { header.put32(i < fatCount ? fatSectors[i] : free) }
        return header + sectors
    }
}
