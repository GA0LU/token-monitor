import Foundation

private func pooled<T>(_ body: () throws -> T) rethrows -> T {
    #if canImport(ObjectiveC)
    return try autoreleasepool(invoking: body)
    #else
    return try body()
    #endif
}

struct FileInfo { var url: URL; var size: UInt64; var modified: Date }

enum FileFinder {
    static func files(under root: URL, since: Date, where match: (URL) -> Bool) -> [FileInfo] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        var out: [FileInfo] = []
        for case let url as URL in e where match(url) {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let modified = v.contentModificationDate, modified >= since else { continue }
            out.append(FileInfo(url: url, size: UInt64(v.fileSize ?? 0), modified: modified))
        }
        return out
    }
}

/// 按文件缓存读取位置，下次只读新增部分。
final class JSONLScanner<P: LineParser> {
    struct Entry { var offset: UInt64 = 0; var size: UInt64 = 0; var parser = P(); var records: [TokenRecord] = [] }
    private(set) var entries: [String: Entry] = [:]
    private(set) var unreadable = 0

    func scan(_ files: [FileInfo], since: Date) -> [TokenRecord] {
        let live = Set(files.map(\.url.path))
        entries = entries.filter { live.contains($0.key) }
        unreadable = 0
        for file in files {
            var entry = entries[file.url.path] ?? Entry()
            if file.size < entry.size { entry = Entry() } // 文件被截断或替换
            if file.size > entry.size {
                do { try read(file.url, into: &entry, since: since); entry.size = file.size } catch { unreadable += 1 }
            }
            entry.records.removeAll { $0.date < since }
            entries[file.url.path] = entry
        }
        return entries.values.flatMap(\.records)
    }

    private func read(_ url: URL, into entry: inout Entry, since: Date) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: entry.offset)
        var pending = Data()
        while true {
            let more: Bool = try pooled {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                // 只有新块里才可能有换行，避免超长行被反复扫描。
                guard let lastNewline = chunk.lastIndex(of: 10) else { pending.append(chunk); return true }
                var block = pending
                block.append(chunk[chunk.startIndex...lastNewline])
                pending = Data(chunk[(lastNewline + 1)...])
                for line in block.split(separator: 10) {
                    guard P.needles.contains(where: { line.range(of: $0) != nil }),
                          let object = Parse.object(Data(line)) else { continue }
                    if let r = entry.parser.parse(object), r.date >= since { entry.records.append(r) }
                }
                entry.offset += UInt64(block.count) // 半行留到下次再读
                return true
            }
            if !more { break }
        }
    }
}

enum Aggregator {
    /// 去重后汇总。同 key 取总量最大的一条（流式写入时后面的更完整），日期取最早。
    static func apply(_ records: [TokenRecord], to usage: inout VendorUsage, now: Date, calendar: Calendar) {
        var unique: [String: TokenRecord] = [:]
        for r in records {
            guard let old = unique[r.key] else { unique[r.key] = r; continue }
            var best = r.tokens.total > old.tokens.total ? r : old
            best.date = min(r.date, old.date)
            unique[r.key] = best
        }
        let dayStart = calendar.startOfDay(for: now)
        var today = TokenCount(), week = TokenCount(), models: [String: Int] = [:]
        for r in unique.values where r.date <= now.addingTimeInterval(300) {
            week = week + r.tokens
            if r.date >= dayStart { today = today + r.tokens }
            models[r.model, default: 0] += r.tokens.total
        }
        usage.today = today
        usage.last7Days = week
        usage.models = models.filter { $0.value > 0 }
            .map { ModelUsage(model: $0.key, tokens: $0.value) }
            .sorted { ($0.tokens, $1.model) > ($1.tokens, $0.model) }
    }
}
