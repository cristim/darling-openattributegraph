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
    func g_releasedOwnerExisting() {
        final class Box { var sub: Subgraph? }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let box = Box()
        box.sub = Subgraph(graph: graph)
        let childOwner = make(box.sub!, 0)
        _ = rule().cachedValue(owner: childOwner.identifier)
        let reader = make(sub, rule: {
            box.sub!.invalidate()
            box.sub = nil
            probe("releasedOwnerExisting", "start \(counts(graph))")
            let value = rule().cachedValue(owner: childOwner.identifier)
            probe("releasedOwnerExisting.inside", "\(value) runs=\(log.runs) \(counts(graph))")
            return value
        })
        probe("releasedOwnerExisting.after", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_releasedOwnerNew() {
        final class Box { var sub: Subgraph? }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let box = Box()
        box.sub = Subgraph(graph: graph)
        let childOwner = make(box.sub!, 0)
        let reader = make(sub, rule: {
            box.sub!.invalidate()
            box.sub = nil
            probe("releasedOwnerNew", "start \(counts(graph))")
            let value = rule().cachedValue(owner: childOwner.identifier)
            probe("releasedOwnerNew.inside", "\(value) runs=\(log.runs) \(counts(graph))")
            return value
        })
        probe("releasedOwnerNew.after", "\(reader.value) runs=\(log.runs) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_liveOffsetOfDestroyedSource() {
        final class Box { var sub: Subgraph? }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let box = Box()
        box.sub = Subgraph(graph: graph)
        let childOwner = make(box.sub!, 0)
        let part = sub.apply { childOwner.unsafeOffset(at: 0, as: Int.self) }
        box.sub!.invalidate()
        probe("liveOffset", "start")
        probe("liveOffset", "\(rule().cachedValue(owner: part.identifier)) \(counts(graph))")
        withExtendedLifetime(graph) {}
    }

    @Test
    func g_liveOffsetPlace() {
        final class Box { var sub: Subgraph? }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let log = Log()
        let source = make(sub, 1)
        func rule(_ key: Int = 0) -> Double_ { Double_(source: source, log: log, key: key) }
        let box = Box()
        box.sub = Subgraph(graph: graph)
        let childOwner = make(box.sub!, 0)
        let part = sub.apply { childOwner.unsafeOffset(at: 0, as: Int.self) }
        probe("offsetPlace.first", "\(rule().cachedValue(owner: part.identifier)) runs=\(log.runs)")
        probe("offsetPlace.source", "\(rule().cachedValue(owner: childOwner.identifier)) runs=\(log.runs)")
        probe("offsetPlace.own", "\(rule().cachedValue(owner: source.identifier)) runs=\(log.runs)")
        withExtendedLifetime(graph) {}
    }
}
