//
//  UpdateProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements only, never for a pull request: prints "PROBE <name> <value>" and asserts nothing.
//  A crash ends the process, so rerun the rest one test at a time with --filter.

import Foundation
import Testing

private func probe(_ name: String, _ value: Any) {
    print("PROBE \(name) \(value)")
    fflush(stdout)
}

private final class Log {
    var events: [String] = []
    func take() -> String {
        defer { events = [] }
        return "[" + events.joined(separator: ",") + "]"
    }
}

private func pooled(_ body: () -> Void) {
    #if canImport(ObjectiveC)
    autoreleasepool { body() }
    #else
    body()
    #endif
}

private struct Closure<Value>: Rule {
    let body: () -> Value
    var value: Value { body() }
}

private struct Observed: Rule, ObservedAttribute {
    let log: Log
    var value: Int { 0 }
    mutating func destroy() { log.events.append("destroy") }
}

private struct Stateful: StatefulRule {
    typealias Value = Int
    let source: Attribute<Int>
    let log: Log
    mutating func updateValue() {
        log.events.append("run(hasValue:\(hasValue))")
        value = source.value
    }
}

private func make(_ subgraph: Subgraph, _ value: Int) -> Attribute<Int> {
    subgraph.apply { Attribute(value: value) }
}

private func make(_ subgraph: Subgraph, rule: @escaping () -> Int) -> Attribute<Int> {
    subgraph.apply { Attribute(Closure(body: rule)) }
}

@discardableResult
private func observed(_ subgraph: Subgraph, _ log: Log) -> Attribute<Int> {
    subgraph.apply {
        let attribute = Attribute(Observed(log: log))
        _ = attribute.value
        return attribute
    }
}

private func flags(_ a: Graph, _ b: Graph) -> String {
    "needs A=\(a.counter(for: .needsUpdate)) B=\(b.counter(for: .needsUpdate))"
        + " contextNeeds A=\(a.counter(for: .contextNeedsUpdate)) B=\(b.counter(for: .contextNeedsUpdate))"
}

private func counters(_ graph: Graph) -> String {
    "transactions=\(graph.counter(for: .transactions)) updates=\(graph.counter(for: .updates)) changes=\(graph.counter(for: .changes))"
}

enum ProbeTarget: String, CaseIterable, Sendable {
    case sameContext, sharedGraph, otherGraph
}

enum ProbePlace: String, CaseIterable, Sendable {
    case outside, inUpdate, inRule
}

/// Runs `body` outside any update, inside an update callback, or inside a rule body of `subgraph`.
private func run(_ place: ProbePlace, in subgraph: Subgraph, _ body: @escaping () -> Void) {
    switch place {
    case .outside:
        body()
    case .inUpdate:
        let rule = make(subgraph, rule: { 0 })
        _ = rule.value
        AnyRuleContext(attribute: rule.identifier).update { body() }
    case .inRule:
        _ = make(subgraph, rule: {
            body()
            return 0
        }).value
    }
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    @Test
    func a_needsUpdate() {
        let log = Log()
        let a = Graph()
        let b = Graph(shared: a)
        a.onUpdate { log.events.append("A") }
        b.onUpdate { log.events.append("B") }
        let subA = Subgraph(graph: a)
        let subB = Subgraph(graph: b)
        let sourceA = make(subA, 1)
        let ruleA = make(subA, rule: { sourceA.value })
        let sourceB = make(subB, 1)
        let ruleB = make(subB, rule: { sourceB.value })
        ruleA.flags = .init(rawValue: 1)
        _ = (ruleA.value, ruleB.value)
        func step(_ name: String, _ body: () -> Void) {
            body()
            probe("a.\(name)", "callbacks=\(log.take()) \(flags(a, b))")
        }
        step("initial") {}
        step("setNeedsUpdateA") { a.setNeedsUpdate() }
        step("secondRequestA") { a.setNeedsUpdate() }
        step("runLoop") { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        step("readCleanRuleA") { _ = ruleA.value }
        step("setValueB") { sourceB.value = 2 }
        step("transactionB") { _ = ruleB.value }
        step("subgraphUpdateB") { subB.update(flags: .init(rawValue: 1)) }
        step("setValueA") { sourceA.value = 2 }
        step("readDirtyRuleA") { _ = ruleA.value }
        step("requestAfterReadA") { a.setNeedsUpdate() }
        step("setValueA2") { sourceA.value = 3 }
        step("subgraphUpdateA") { subA.update(flags: .init(rawValue: 1)) }
        step("requestAfterUpdateA") { a.setNeedsUpdate() }
        step("requestB") { b.setNeedsUpdate() }
    }
    @Test
    func a_requestInsideRule() {
        let log = Log()
        let a = Graph()
        let b = Graph(shared: a)
        a.onUpdate { log.events.append("A") }
        b.onUpdate { log.events.append("B") }
        let sub = Subgraph(graph: a)
        let rule = make(sub, rule: {
            a.setNeedsUpdate()
            log.events.append("requested(\(flags(a, b)))")
            return 0
        })
        _ = rule.value
        probe("a.insideRule", "callbacks=\(log.take()) \(flags(a, b))")
    }
    @Test(arguments: ProbeTarget.allCases, ProbePlace.allCases)
    func b_invalidateValue(target: ProbeTarget, place: ProbePlace) {
        let log = Log()
        let first = Graph()
        let shared = Graph(shared: first)
        let other = Graph()
        first.onInvalidation { _ in log.events.append("first") }
        shared.onInvalidation { _ in log.events.append("shared") }
        other.onInvalidation { _ in log.events.append("other") }
        let subgraphs = [Subgraph(graph: first), Subgraph(graph: shared), Subgraph(graph: other)]
        let index = ProbeTarget.allCases.firstIndex(of: target)!
        let source = make(subgraphs[index], 1)
        let rule = make(subgraphs[index], rule: { source.value })
        _ = rule.value
        log.events = []
        probe("b.value.\(target).\(place)", "start")
        run(place, in: subgraphs[0]) { rule.invalidateValue() }
        probe("b.value.\(target).\(place)", "callbacks=\(log.take())")
    }
    @Test(arguments: ProbeTarget.allCases, ProbePlace.allCases)
    func b_invalidateAll(target: ProbeTarget, place: ProbePlace) {
        let log = Log()
        let first = Graph()
        let shared = Graph(shared: first)
        let other = Graph()
        first.onInvalidation { _ in log.events.append("first") }
        shared.onInvalidation { _ in log.events.append("shared") }
        other.onInvalidation { _ in log.events.append("other") }
        let subgraphs = [Subgraph(graph: first), Subgraph(graph: shared), Subgraph(graph: other)]
        for subgraph in subgraphs {
            let source = make(subgraph, 1)
            _ = make(subgraph, rule: { source.value }).value
        }
        let graph = [first, shared, other][ProbeTarget.allCases.firstIndex(of: target)!]
        log.events = []
        probe("b.all.\(target).\(place)", "start")
        run(place, in: subgraphs[0]) { graph.invalidateAllValues() }
        probe("b.all.\(target).\(place)", "callbacks=\(log.take())")
    }
    @Test
    func c_valuesAfterInvalidateAll() {
        let log = Log()
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let initial = make(sub, 1)
        let set = make(sub, 1)
        let rule = make(sub, rule: { set.value })
        let stateful = sub.apply { Attribute(Stateful(source: set, log: log)) }
        _ = (initial.value, rule.value, stateful.value)
        set.value = 5
        _ = (rule.value, stateful.value)
        log.events = []
        func state(_ name: String) {
            for (label, attribute) in [("initialInput", initial), ("setInput", set), ("rule", rule), ("stateful", stateful)] {
                probe("c.\(name).\(label)", "hasValue=\(attribute.identifier.hasValue) state=\(attribute.identifier.valueState.rawValue)")
            }
        }
        state("before")
        graph.invalidateAllValues()
        state("after")
        probe("c.statefulValue", stateful.value)
        probe("c.statefulRuns", log.take())
        state("afterStatefulRead")
    }
    @Test
    func c_readRuleAfterInvalidateAll() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let source = make(sub, 1)
        let rule = make(sub, rule: { source.value })
        _ = rule.value
        source.value = 5
        _ = rule.value
        graph.invalidateAllValues()
        probe("c.ruleRead", "start")
        probe("c.ruleRead", rule.value)
    }
    @Test
    func c_readInputAfterInvalidateAll() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let source = make(sub, 1)
        source.value = 5
        _ = source.value
        graph.invalidateAllValues()
        probe("c.inputRead", "start")
        probe("c.inputRead", source.value)
    }
    @Test
    func c_ruleInvalidatesAllWhileRunning() {
        let log = Log()
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let rule = make(sub, rule: {
            log.events.append("run")
            if log.events.count == 1 {
                graph.invalidateAllValues()
            }
            return log.events.count
        })
        probe("c.whileRunning.first", rule.value)
        probe("c.whileRunning.state", "hasValue=\(rule.identifier.hasValue) state=\(rule.identifier.valueState.rawValue)")
        probe("c.whileRunning.second", rule.value)
        probe("c.whileRunning.runs", log.events.count)
    }
    @Test(arguments: [false, true])
    func d_endOnce(wasDeferring: Bool) {
        let log = Log()
        let graph = Graph()
        let first = Subgraph(graph: graph)
        let second = Subgraph(graph: graph)
        observed(first, log)
        observed(second, log)
        let outer = graph.beginDeferringSubgraphInvalidation()
        let inner = graph.beginDeferringSubgraphInvalidation()
        probe("d.begin", "\(outer),\(inner)")
        first.invalidate()
        probe("d.end\(wasDeferring).whileOpen", log.events.count)
        graph.endDeferringSubgraphInvalidation(wasDeferring: wasDeferring)
        probe("d.end\(wasDeferring).afterOneEnd", log.events.count)
        second.invalidate()
        probe("d.end\(wasDeferring).secondInvalidated", log.events.count)
        graph.endDeferringSubgraphInvalidation(wasDeferring: !wasDeferring)
        probe("d.end\(wasDeferring).afterOtherEnd", log.events.count)
    }
    @Test(arguments: [false, true])
    func d_otherContext(sharedGraph: Bool) {
        let log = Log()
        let a = Graph()
        let b = sharedGraph ? Graph(shared: a) : Graph()
        let sub = Subgraph(graph: b)
        observed(sub, log)
        let was = a.beginDeferringSubgraphInvalidation()
        sub.invalidate()
        probe("d.otherContext.shared\(sharedGraph).whileOpen", log.events.count)
        a.endDeferringSubgraphInvalidation(wasDeferring: was)
        probe("d.otherContext.shared\(sharedGraph).afterEnd", log.events.count)
    }
    @Test(arguments: [false, true])
    func d_releasedWhileOpen(sharedGraph: Bool) {
        let log = Log()
        let survivor = Graph()
        pooled {
            let graph = sharedGraph ? Graph(shared: survivor) : Graph()
            let sub = Subgraph(graph: graph)
            observed(sub, log)
            _ = graph.beginDeferringSubgraphInvalidation()
            sub.invalidate()
            probe("d.released.shared\(sharedGraph).whileOpen", log.events.count)
        }
        probe("d.released.shared\(sharedGraph).afterRelease", log.events.count)
        let later = Subgraph(graph: survivor)
        observed(later, log)
        later.invalidate()
        probe("d.released.shared\(sharedGraph).afterLaterInvalidate", log.events.count)
    }
    @Test
    func e_counters() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        func step(_ name: String, _ body: () -> Void) {
            body()
            probe("e.\(name)", counters(graph))
        }
        step("start") {}
        let source = make(sub, 1)
        let rule = make(sub, rule: { source.value })
        rule.flags = .init(rawValue: 1)
        step("created") {}
        step("firstRead") { _ = rule.value }
        step("cleanRead") { _ = rule.value }
        step("updateCallback") { AnyRuleContext(attribute: rule.identifier).update {} }
        step("updateCallbackReading") { AnyRuleContext(attribute: rule.identifier).update { _ = source.value } }
        step("cleanSubgraphUpdate") { sub.update(flags: .init(rawValue: 1)) }
        step("setValue") { source.value = 2 }
        step("dirtySubgraphUpdate") { sub.update(flags: .init(rawValue: 1)) }
        step("setSameValue") { source.value = 2 }
        step("invalidateValue") { rule.invalidateValue() }
        step("readInvalidated") { _ = rule.value }
    }
    @Test(arguments: [false, true])
    func f_recordedByCallback(ruleReadFirst: Bool) {
        let log = Log()
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let source = make(sub, 1)
        let rule = make(sub, rule: {
            log.events.append("run")
            return 0
        })
        if ruleReadFirst {
            _ = rule.value
        }
        log.events = []
        AnyRuleContext(attribute: rule.identifier).update { _ = source.value }
        probe("f.readFirst\(ruleReadFirst).afterCallback", "runs=\(log.take()) state=\(rule.identifier.valueState.rawValue)")
        source.value = 2
        probe("f.readFirst\(ruleReadFirst).afterSet", "state=\(rule.identifier.valueState.rawValue)")
        _ = rule.value
        probe("f.readFirst\(ruleReadFirst).afterRead", "runs=\(log.take())")
    }
    @Test
    func f_createdByCallback() {
        let log = Log()
        let graph = Graph()
        let ruleSubgraph = Subgraph(graph: graph)
        let callerSubgraph = Subgraph(graph: graph)
        let rule = make(ruleSubgraph, rule: { 0 })
        _ = rule.value
        callerSubgraph.apply {
            AnyRuleContext(attribute: rule.identifier).update {
                let current = Subgraph.current
                probe("f.current", "rule=\(current === ruleSubgraph) caller=\(current === callerSubgraph) none=\(current == nil)")
                let created = Attribute(Observed(log: log))
                _ = created.value
                probe("f.created", "inRule=\(created.subgraph === ruleSubgraph) inCaller=\(created.subgraph === callerSubgraph)")
            }
        }
        ruleSubgraph.invalidate()
        probe("f.destroyedWithRuleSubgraph", log.events.count)
    }
    @Test
    func f_createdByCallbackWithoutCurrent() {
        let log = Log()
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let rule = make(sub, rule: { 0 })
        _ = rule.value
        let previous = Subgraph.current
        Subgraph.current = nil
        AnyRuleContext(attribute: rule.identifier).update {
            probe("f.noCurrent", "none=\(Subgraph.current == nil)")
            guard Subgraph.current != nil else { return }
            observed(Subgraph.current!, log)
        }
        Subgraph.current = previous
        sub.invalidate()
        probe("f.noCurrent.destroyed", log.events.count)
    }

    @Test
    func g_set_outside() {
        for target in ProbeTarget.allCases {
            let log = Log()
            let first = Graph()
            let shared = Graph(shared: first)
            let other = Graph()
            first.onInvalidation { _ in log.events.append("first") }
            shared.onInvalidation { _ in log.events.append("shared") }
            other.onInvalidation { _ in log.events.append("other") }
            let subgraphs = [Subgraph(graph: first), Subgraph(graph: shared), Subgraph(graph: other)]
            let index = ProbeTarget.allCases.firstIndex(of: target)!
            let source = make(subgraphs[index], 1)
            let rule = make(subgraphs[index], rule: { source.value })
            rule.flags = .init(rawValue: 1)
            _ = rule.value
            log.events = []
            probe("g.set.\(target).outside", "start")
            run(.outside, in: subgraphs[0]) { source.value = 2 }
            probe("g.set.\(target).outside", "callbacks=\(log.take()) state=\(rule.identifier.valueState.rawValue)")
            source.value = 3
            probe("g.set.\(target).outside.secondSetOutside", "callbacks=\(log.take())")
        }
    }

    @Test
    func g_set_inUpdate() {
        for target in ProbeTarget.allCases {
            let log = Log()
            let first = Graph()
            let shared = Graph(shared: first)
            let other = Graph()
            first.onInvalidation { _ in log.events.append("first") }
            shared.onInvalidation { _ in log.events.append("shared") }
            other.onInvalidation { _ in log.events.append("other") }
            let subgraphs = [Subgraph(graph: first), Subgraph(graph: shared), Subgraph(graph: other)]
            let index = ProbeTarget.allCases.firstIndex(of: target)!
            let source = make(subgraphs[index], 1)
            let rule = make(subgraphs[index], rule: { source.value })
            rule.flags = .init(rawValue: 1)
            _ = rule.value
            log.events = []
            probe("g.set.\(target).inUpdate", "start")
            run(.inUpdate, in: subgraphs[0]) { source.value = 2 }
            probe("g.set.\(target).inUpdate", "callbacks=\(log.take()) state=\(rule.identifier.valueState.rawValue)")
            source.value = 3
            probe("g.set.\(target).inUpdate.secondSetOutside", "callbacks=\(log.take())")
        }
    }

    @Test
    func g_set_inRule() {
        for target in ProbeTarget.allCases {
            let log = Log()
            let first = Graph()
            let shared = Graph(shared: first)
            let other = Graph()
            first.onInvalidation { _ in log.events.append("first") }
            shared.onInvalidation { _ in log.events.append("shared") }
            other.onInvalidation { _ in log.events.append("other") }
            let subgraphs = [Subgraph(graph: first), Subgraph(graph: shared), Subgraph(graph: other)]
            let index = ProbeTarget.allCases.firstIndex(of: target)!
            let source = make(subgraphs[index], 1)
            let rule = make(subgraphs[index], rule: { source.value })
            rule.flags = .init(rawValue: 1)
            _ = rule.value
            log.events = []
            probe("g.set.\(target).inRule", "start")
            run(.inRule, in: subgraphs[0]) { source.value = 2 }
            probe("g.set.\(target).inRule", "callbacks=\(log.take()) state=\(rule.identifier.valueState.rawValue)")
            source.value = 3
            probe("g.set.\(target).inRule.secondSetOutside", "callbacks=\(log.take())")
        }
    }

    @Test
    func g_requestSurvivesOtherContext() {
        let log = Log()
        let a = Graph()
        let b = Graph(shared: a)
        a.onUpdate { log.events.append("A") }
        b.onUpdate { log.events.append("B") }
        let subA = Subgraph(graph: a)
        let subB = Subgraph(graph: b)
        let ruleA = make(subA, rule: { 0 })
        let sourceB = make(subB, 1)
        let ruleB = make(subB, rule: { sourceB.value })
        ruleB.flags = .init(rawValue: 1)
        _ = (ruleA.value, ruleB.value)
        func step(_ name: String, _ body: () -> Void) {
            body()
            probe("g.other.\(name)", "callbacks=\(log.take()) \(flags(a, b))")
        }
        step("requestA") { a.setNeedsUpdate() }
        step("readB") { _ = ruleB.value }
        step("cleanSubgraphUpdateA") { subA.update(flags: .init(rawValue: 1)) }
        step("setB") { sourceB.value = 2 }
        step("dirtySubgraphUpdateB") { subB.update(flags: .init(rawValue: 1)) }
        step("readA") { _ = ruleA.value }
    }

    @Test
    func g_invalidateOtherGraphInUpdate() {
        let first = Graph()
        let other = Graph()
        let sub = Subgraph(graph: first)
        let rule = make(Subgraph(graph: other), rule: { 0 })
        _ = rule.value
        probe("g.allOtherInUpdate", "start")
        run(.inUpdate, in: sub) { other.invalidateAllValues() }
        probe("g.allOtherInUpdate", "state=\(rule.identifier.valueState.rawValue)")
    }

    @Test
    func g_deferSharedInvalidateInRule() {
        let log = Log()
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let doomed = Subgraph(graph: graph)
        observed(doomed, log)
        _ = make(sub, rule: {
            let was = graph.beginDeferringSubgraphInvalidation()
            doomed.invalidate()
            graph.endDeferringSubgraphInvalidation(wasDeferring: was)
            probe("g.deferInRule", "was=\(was) destroyed=\(log.events.count)")
            return 0
        }).value
        probe("g.deferInRule.after", log.events.count)
    }
}
