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
    func g_equalRule() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        _ = rule().cachedValue(owner: owner.identifier)
        probe("equalRule", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_otherOwnerSameSubgraph() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let other = make(sub, 0)
        _ = rule().cachedValue(owner: owner.identifier)
        probe("otherOwner", "\(rule().cachedValue(owner: other.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_sameHashUnequal() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        _ = rule().cachedValue(owner: owner.identifier)
        probe("sameHashUnequal", "\(rule(1).cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("sameHashUnequal.first", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_otherTypeSameHash() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        _ = rule().cachedValue(owner: owner.identifier)
        probe("otherType", "\(Parity(source: source, log: log).cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_childOwner() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        _ = rule().cachedValue(owner: owner.identifier)
        probe("childOwner", "\(rule().cachedValue(owner: childOwner.identifier)) runs=\(log.runs) \(counts(graph))")
        child.invalidate()
        probe("childOwner.invalidated", "\(String(describing: rule().cachedValueIfExists(owner: owner.identifier))) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_missingNoCache() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        probe("missingNoCache", "start")
        probe("missingNoCache", "\(String(describing: rule().cachedValueIfExists(owner: owner.identifier))) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_missingKey() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        _ = rule().cachedValue(owner: owner.identifier)
        probe("missingKey", "start")
        probe("missingKey", "\(String(describing: rule(1).cachedValueIfExists(owner: owner.identifier))) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_missingInChild() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        _ = rule().cachedValue(owner: owner.identifier)
        probe("missingInChild", "start")
        probe("missingInChild", "\(String(describing: rule().cachedValueIfExists(owner: childOwner.identifier))) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_missingNoCacheCurrent() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        sub.apply {
            probe("missingCurrent", "start")
            probe("missingCurrent", "\(String(describing: rule().cachedValueIfExists(owner: nil))) runs=\(log.runs) \(counts(graph))")
        }
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerInOtherSubgraphOfRule() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(owner: childOwner.identifier)
        })
        probe("ownerOther.read", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        sub.invalidate()
        probe("ownerOther.readerGone", "\("-") runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerSubgraphGoneUnderReader() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        let reader = make(sub, rule: {
            log.outer += 1
            return childOwner.identifier.rawValue == 0 || log.outer > 1 ? -1 : rule().cachedValue(owner: childOwner.identifier)
        })
        probe("ownerGoneReader.read", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        child.invalidate()
        probe("ownerGoneReader.state", "\(reader.valueState.rawValue) runs=\(log.runs) \(counts(graph))")
        probe("ownerGoneReader.again", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_invalidateAll() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        _ = rule().cachedValue(owner: owner.identifier)
        graph.invalidateAllValues()
        probe("invalidateAll.after", "\(rule().cachedValue(owner: owner.identifier)) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_optionNested0() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(options: .init(rawValue: 0), owner: owner.identifier)
        })
        probe("nested0.first", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        source.value = 5
        probe("nested0.second", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        source.value = 6
        probe("nested0.third", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_optionNested1() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        let owner = make(sub, 0)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(options: .init(rawValue: 1), owner: owner.identifier)
        })
        probe("nested1.first", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        source.value = 5
        probe("nested1.second", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        source.value = 6
        probe("nested1.third", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }
}
