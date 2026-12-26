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
    func g_ruleOwner0() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let ownerRule = make(sub, rule: { 7 })
        // the owner was never evaluated
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(owner: ownerRule.identifier)
        })
        probe("ruleOwner0.first", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        source.value = 5
        probe("ruleOwner0.changed", "reader=\(reader.valueState.rawValue) owner=\(ownerRule.valueState.rawValue)")
        probe("ruleOwner0.second", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ruleOwner1() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let ownerRule = make(sub, rule: { 7 })
        _ = ownerRule.value
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(owner: ownerRule.identifier)
        })
        probe("ruleOwner1.first", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        source.value = 5
        probe("ruleOwner1.changed", "reader=\(reader.valueState.rawValue) owner=\(ownerRule.valueState.rawValue)")
        probe("ruleOwner1.second", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_selfOwner() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let reader = make(sub, rule: {
            log.outer += 1
            return rule().cachedValue(owner: AnyAttribute.current!)
        })
        probe("selfOwner.first", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        source.value = 5
        probe("selfOwner.changed", "reader=\(reader.valueState.rawValue)")
        probe("selfOwner.second", "\(reader.value) runs=\(log.runs) outer=\(log.outer)")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_ownerInvalidatedInRule() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        _ = rule().cachedValue(owner: childOwner.identifier)
        let reader = make(sub, rule: {
            child.invalidate()
            probe("ownerInvalidated", "start")
            return rule().cachedValue(owner: childOwner.identifier)
        })
        probe("ownerInvalidated", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }
}
