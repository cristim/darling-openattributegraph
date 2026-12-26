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
    func g_newKeyDyingOwner() {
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
            probe("newKey", "start \(counts(graph))")
            let value = rule(1).cachedValue(owner: childOwner.identifier)
            probe("newKey.inside", "\(value) runs=\(log.runs) \(counts(graph))")
            return value
        })
        probe("newKey.after", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_dyingOwnerDeferred() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        _ = rule().cachedValue(owner: childOwner.identifier)
        let was = graph.beginDeferringSubgraphInvalidation()
        child.invalidate()
        probe("deferred", "start")
        probe("deferred.existing", "\(rule().cachedValue(owner: childOwner.identifier)) runs=\(log.runs) \(counts(graph))")
        graph.endDeferringSubgraphInvalidation(wasDeferring: was)
        probe("deferred.ended", counts(graph))
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_offsetOwner() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let child = Subgraph(graph: graph)
        let childOwner = make(child, 0)
        let other = Subgraph(graph: graph)
        let part = child.apply { source.unsafeOffset(at: 0, as: Int.self) }
        _ = other
        child.invalidate()
        probe("offsetOwner", "start")
        probe("offsetOwner", "\(rule().cachedValue(owner: part.identifier)) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }
}
