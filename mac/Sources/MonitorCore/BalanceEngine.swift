import Foundation

public protocol ProviderSecrets: Sendable {
    func providerSecret(_ id: UUID) throws -> ProviderSecret?
}

/// 查询所有自定义服务商，记住上次成功的数字和花费估算。
public actor BalanceEngine {
    private let client: BalanceClient
    private let secrets: ProviderSecrets
    private let calendar: Calendar
    private let ledgerFile: URL?
    private var ledger: SpendLedger
    private var readings: [UUID: BalanceReading] = [:]
    private var failures: [UUID: BalanceFailure] = [:]
    private var configs: [ProviderConfig] = []

    /// `previous` 是上次保存的快照，重新打开 app 后先显示它。
    public init(client: BalanceClient = BalanceClient(), secrets: ProviderSecrets, ledgerFile: URL? = nil, previous: [ProviderBalance] = [],
                calendar: Calendar = .current) {
        self.client = client; self.secrets = secrets; self.ledgerFile = ledgerFile; self.calendar = calendar
        ledger = ledgerFile.flatMap { SnapshotStore.read(SpendLedger.self, from: $0) } ?? SpendLedger()
        readings = Dictionary(previous.compactMap { p in p.reading.map { (p.id, $0) } }, uniquingKeysWith: { $1 })
    }

    public func setConfigs(_ list: [ProviderConfig]) {
        for old in configs where list.first(where: { $0.id == old.id })?.connection != old.connection {
            // 换了接口或删掉了，旧数字不再代表这个账号。
            readings[old.id] = nil; failures[old.id] = nil; ledger.entries[old.id] = nil
        }
        configs = list
        let ids = Set(list.map(\.id))
        readings = readings.filter { ids.contains($0.key) }
        failures = failures.filter { ids.contains($0.key) }
        ledger.keep(ids)
        save()
    }

    /// 换了密钥可能就换了账号，花费要重新开始算。
    public func forget(_ id: UUID) { readings[id] = nil; failures[id] = nil; ledger.entries[id] = nil; save() }

    public func refresh(now: Date = Date()) async {
        let client = client, secrets = secrets
        let list = configs.filter { $0.kind != .manual }
        await withTaskGroup(of: (ProviderConfig, Result<BalanceReading, BalanceFailure>).self) { group in
            for c in list {
                group.addTask {
                    do {
                        // 不需要密钥的自定义接口不去碰钥匙串。
                        guard let s = c.isKeyless == true ? ProviderSecret(key: "") : try secrets.providerSecret(c.id) else { return (c, .failure(BalanceFailure("钥匙串里没有这个密钥，请重新填写", needsKey: true))) }
                        return (c, .success(try await client.read(c, s, now: now)))
                    } catch let e as BalanceFailure { return (c, .failure(e)) }
                    catch { return (c, .failure(BalanceFailure(error.localizedDescription))) }
                }
            }
            for await (c, result) in group {
                // 查询途中改了设置，这个结果就作废。
                guard configs.first(where: { $0.id == c.id })?.connection == c.connection else { continue }
                switch result {
                case .success(let r):
                    readings[c.id] = r; failures[c.id] = nil
                    if r.spend.isEmpty, !r.isUnlimited, let m = r.main { ledger.record(c.id, m, at: now, calendar: calendar) }
                case .failure(let f): failures[c.id] = f
                }
            }
        }
        save()
    }

    public func balances(now: Date = Date()) -> [ProviderBalance] {
        configs.map { c in
            if c.kind == .manual { return ProviderBalance(config: c, reading: c.manualReading) }
            let r = readings[c.id]
            var b = ProviderBalance(config: c, reading: r, error: failures[c.id]?.errorDescription,
                                    estimate: r?.spend.isEmpty == true ? ledger.estimate(c.id, at: now, calendar: calendar) : nil)
            b.needsKey = failures[c.id]?.needsKey ?? false
            return b
        }
    }

    private func save() { if let ledgerFile { try? SnapshotStore.write(ledger, to: ledgerFile) } }
}

extension ProviderConfig {
    /// 手动记录直接来自设置，不查询，也不估算花费。
    public var manualReading: BalanceReading? {
        guard let m = manual else { return nil }
        var r = BalanceReading(amounts: [Money(currency: currency, remaining: m.remaining, total: m.total)], observedAt: m.updatedAt)
        r.period = m.endsAt.map { BalancePeriod(start: m.startedAt, end: $0, resets: m.resets) }
        return r
    }
}
