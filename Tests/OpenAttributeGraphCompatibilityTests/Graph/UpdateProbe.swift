//
//  UpdateProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements of cached rule values only, never for a pull request: prints "PROBE <name> <value>", asserts nothing.

import Foundation
import Testing

private func probe(_ name: String, _ value: Any) {
    print("PROBE \(name) \(value)")
    fflush(stdout)
}

private final class Log {
    var runs = 0
    var outer = 0
}

private struct Double_: Rule, Hashable {
    let source: Attribute<Int>
    let log: Log
    var key = 0
    var value: Int {
        log.runs += 1
        return source.value * 2
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source && lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(source.identifier.rawValue) }
}

private struct Parity: Rule, Hashable {
    let source: Attribute<Int>
    let log: Log
    var value: Int {
        log.runs += 1
        return source.value % 2
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.source == rhs.source }
    func hash(into hasher: inout Hasher) { hasher.combine(source.identifier.rawValue) }
}

private struct Closure<Value>: Rule {
    let body: () -> Value
    var value: Value { body() }
}

private func make(_ subgraph: Subgraph, _ value: Int) -> Attribute<Int> {
    subgraph.apply { Attribute(value: value) }
}

private func make(_ subgraph: Subgraph, rule: @escaping () -> Int) -> Attribute<Int> {
    subgraph.apply { Attribute(Closure(body: rule)) }
}

private func counts(_ graph: Graph) -> String {
    "nodes=\(graph.counter(for: .nodes)) transactions=\(graph.counter(for: .transactions)) updates=\(graph.counter(for: .updates))"
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    @Test
    func g_share() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let other = make(sub, 0)
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        probe("share.start", counts(graph))
        probe("share.ifExistsBefore", "\(String(describing: Double_(source: source, log: log).cachedValueIfExists(owner: owner.identifier))) runs=\(log.runs)")
        probe("share.first", "\(Double_(source: source, log: log).cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("share.equalRule", "\(Double_(source: source, log: log).cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("share.otherOwnerSameSubgraph", "\(Double_(source: source, log: log).cachedValue(owner: other.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("share.sameHashUnequal", "\(Double_(source: source, log: log, key: 1).cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("share.otherTypeSameHash", "\(Parity(source: source, log: log).cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("share.childOwnerIfExists", "\(String(describing: Double_(source: source, log: log).cachedValueIfExists(owner: childOwner.identifier)))")
        probe("share.childOwner", "\(Double_(source: source, log: log).cachedValue(owner: childOwner.identifier)) runs=\(log.runs) \(counts(graph))")
        child.invalidate()
        probe("share.childInvalidated", counts(graph))
        probe("share.ownerStill", "\(String(describing: Double_(source: source, log: log).cachedValueIfExists(owner: owner.identifier))) runs=\(log.runs)")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerNilCurrent() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        sub.apply {
            probe("nilCurrent.start", counts(graph))
            probe("nilCurrent.value", "\(Double_(source: source, log: log).cachedValue(owner: nil)) runs=\(log.runs) \(counts(graph))")
        }
        probe("nilCurrent.sharedWithOwner", String(describing: Double_(source: source, log: log).cachedValueIfExists(owner: owner.identifier)))
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerNilNoCurrent() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        probe("nilNone.start", "current=\(Subgraph.current == nil ? "nil" : "set")")
        probe("nilNone.value", "\(Double_(source: source, log: log).cachedValue(owner: nil)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerNilIfExistsNoCurrent() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        probe("nilNoneIfExists.start", "")
        probe("nilNoneIfExists.value", String(describing: Double_(source: source, log: log).cachedValueIfExists(owner: nil)))
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerNilInRule() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let reader = make(sub, rule: {
            log.outer += 1
            return Double_(source: source, log: log).cachedValue(owner: nil)
        })
        probe("nilInRule.start", counts(graph))
        probe("nilInRule.first", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        source.value = 5
        probe("nilInRule.changed", "state=\(reader.valueState.rawValue)")
        probe("nilInRule.second", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerGone() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let child = Subgraph(graph: graph)
        let gone = make(child, 0)
        child.invalidate()
        sub.apply {
            probe("gone.start", "")
            probe("gone.value", "\(Double_(source: source, log: log).cachedValue(owner: gone.identifier)) \(counts(graph))")
            probe("gone.inCurrent", String(describing: Double_(source: source, log: log).cachedValueIfExists(owner: nil)))
        }
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_changeOutside() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let rule = Double_(source: source, log: log)
        probe("outside.first", "\(rule.cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("outside.clean", "\(rule.cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        source.value = 5
        probe("outside.ifExistsStale", "\(String(describing: rule.cachedValueIfExists(owner: owner.identifier))) runs=\(log.runs) \(counts(graph))")
        probe("outside.afterwards", "\(rule.cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_equalResult() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let reader = make(sub, rule: {
            log.outer += 1
            return Parity(source: source, log: log).cachedValue(owner: owner.identifier)
        })
        _ = reader.value
        source.value = 3
        probe("equal.afterSet", "state=\(reader.valueState.rawValue)")
        probe("equal.read", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        source.value = 4
        probe("equal.readChanged", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_unused() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        var use = true
        let toggle = make(sub, 0)
        let reader = make(sub, rule: {
            _ = toggle.value
            return use ? Double_(source: source, log: log).cachedValue(owner: owner.identifier) : -1
        })
        reader.flags = .init(rawValue: 1)
        _ = reader.value
        probe("unused.inUse", counts(graph))
        use = false
        for i in 1 ... 8 {
            toggle.value = i
            sub.update(flags: .init(rawValue: 1))
            _ = reader.value
            probe("unused.round\(i)", counts(graph))
        }
        source.value = 7
        sub.update(flags: .init(rawValue: 1))
        probe("unused.sourceSet", "runs=\(log.runs) \(counts(graph))")
        probe("unused.ifExists", "\(String(describing: Double_(source: source, log: log).cachedValueIfExists(owner: owner.identifier))) runs=\(log.runs)")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_manyKeys() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        for i in 0 ..< 200 {
            _ = Double_(source: source, log: log, key: i).cachedValue(owner: owner.identifier)
        }
        probe("many.outside", "runs=\(log.runs) \(counts(graph))")
        probe("many.firstIfExists", String(describing: Double_(source: source, log: log, key: 0).cachedValueIfExists(owner: owner.identifier)))
        probe("many.lastIfExists", String(describing: Double_(source: source, log: log, key: 199).cachedValueIfExists(owner: owner.identifier)))
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_release() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        weak var held: Log?
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        do {
            let own = Log()
            held = own
            _ = Double_(source: source, log: own).cachedValue(owner: childOwner.identifier)
        }
        probe("release.cached", "alive=\(held != nil) \(counts(graph))")
        child.invalidate()
        probe("release.invalidated", "alive=\(held != nil) \(counts(graph))")
        _ = log
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_option1() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let options = 1
        func rule() -> Double_ { Double_(source: source, log: log) }
        probe("option\(options).start", "")
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(options: .init(rawValue: 1), owner: owner.identifier)
        })
        probe("option\(options).first", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        source.value = 5
        probe("option\(options).set", "state=\(reader.valueState.rawValue)")
        probe("option\(options).second", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        probe("option\(options).outside", "\(rule().cachedValue(options: .init(rawValue: 1), owner: owner.identifier)) runs=\(log.runs)")
        source.value = 6
        probe("option\(options).outsideAfterSet", "\(rule().cachedValue(options: .init(rawValue: 1), owner: owner.identifier)) runs=\(log.runs)")
        probe("option\(options).plainAfter", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_option2() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let options = 2
        func rule() -> Double_ { Double_(source: source, log: log) }
        probe("option\(options).start", "")
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(options: .init(rawValue: 2), owner: owner.identifier)
        })
        probe("option\(options).first", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        source.value = 5
        probe("option\(options).set", "state=\(reader.valueState.rawValue)")
        probe("option\(options).second", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        probe("option\(options).outside", "\(rule().cachedValue(options: .init(rawValue: 2), owner: owner.identifier)) runs=\(log.runs)")
        source.value = 6
        probe("option\(options).outsideAfterSet", "\(rule().cachedValue(options: .init(rawValue: 2), owner: owner.identifier)) runs=\(log.runs)")
        probe("option\(options).plainAfter", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_option4() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let options = 4
        func rule() -> Double_ { Double_(source: source, log: log) }
        probe("option\(options).start", "")
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(options: .init(rawValue: 4), owner: owner.identifier)
        })
        probe("option\(options).first", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        source.value = 5
        probe("option\(options).set", "state=\(reader.valueState.rawValue)")
        probe("option\(options).second", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        probe("option\(options).outside", "\(rule().cachedValue(options: .init(rawValue: 4), owner: owner.identifier)) runs=\(log.runs)")
        source.value = 6
        probe("option\(options).outsideAfterSet", "\(rule().cachedValue(options: .init(rawValue: 4), owner: owner.identifier)) runs=\(log.runs)")
        probe("option\(options).plainAfter", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_option8() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let options = 8
        func rule() -> Double_ { Double_(source: source, log: log) }
        probe("option\(options).start", "")
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(options: .init(rawValue: 8), owner: owner.identifier)
        })
        probe("option\(options).first", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        source.value = 5
        probe("option\(options).set", "state=\(reader.valueState.rawValue)")
        probe("option\(options).second", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        probe("option\(options).outside", "\(rule().cachedValue(options: .init(rawValue: 8), owner: owner.identifier)) runs=\(log.runs)")
        source.value = 6
        probe("option\(options).outsideAfterSet", "\(rule().cachedValue(options: .init(rawValue: 8), owner: owner.identifier)) runs=\(log.runs)")
        probe("option\(options).plainAfter", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_option16() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        let options = 16
        func rule() -> Double_ { Double_(source: source, log: log) }
        probe("option\(options).start", "")
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(options: .init(rawValue: 16), owner: owner.identifier)
        })
        probe("option\(options).first", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        source.value = 5
        probe("option\(options).set", "state=\(reader.valueState.rawValue)")
        probe("option\(options).second", "\(reader.value) runs=\(log.runs) outer=\(log.outer) \(counts(graph))")
        probe("option\(options).outside", "\(rule().cachedValue(options: .init(rawValue: 16), owner: owner.identifier)) runs=\(log.runs)")
        source.value = 6
        probe("option\(options).outsideAfterSet", "\(rule().cachedValue(options: .init(rawValue: 16), owner: owner.identifier)) runs=\(log.runs)")
        probe("option\(options).plainAfter", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }
}
