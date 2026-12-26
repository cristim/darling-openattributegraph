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
    func g_looseOffset() {
        final class Box { var sub: Subgraph? }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let box = Box()
        box.sub = Subgraph(graph: graph)
        let childOwner = make(box.sub!, 0)
        let saved = Subgraph.current
        Subgraph.current = nil
        probe("looseOffset", "start current=\(Subgraph.current == nil ? "nil" : "set")")
        let part = childOwner.unsafeOffset(at: 0, as: Int.self)
        probe("looseOffset.offset", counts(graph))
        probe("looseOffset.first", "\(rule().cachedValue(owner: part.identifier)) runs=\(log.runs) \(counts(graph))")
        probe("looseOffset.source", "\(rule().cachedValue(owner: childOwner.identifier)) runs=\(log.runs)")
        probe("looseOffset.other", "\(rule().cachedValue(owner: source.identifier)) runs=\(log.runs)")
        Subgraph.current = saved
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_looseOffsetGone() {
        final class Box { var sub: Subgraph? }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let box = Box()
        box.sub = Subgraph(graph: graph)
        let childOwner = make(box.sub!, 0)
        let saved = Subgraph.current
        Subgraph.current = nil
        probe("looseOffsetGone", "start current=\(Subgraph.current == nil ? "nil" : "set")")
        let part = childOwner.unsafeOffset(at: 0, as: Int.self)
        probe("looseOffsetGone.offset", counts(graph))
        box.sub!.invalidate()
        probe("looseOffsetGone.invalidated", counts(graph))
        probe("looseOffsetGone", "\(rule().cachedValue(owner: part.identifier)) runs=\(log.runs)")
        Subgraph.current = saved
        withExtendedLifetime(graph) {}
    }
}
