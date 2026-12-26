//
//  UpdateCancellationTests.swift
//  OpenAttributeGraphShimsTests

import Foundation
import OpenAttributeGraphShims
import Testing

private final class Log {
    var runs: [String: Int] = [:]
    var seen: [String] = []

    func run(_ label: String) -> Int {
        runs[label, default: 0] += 1
        return runs[label]!
    }
}

/// A stateful rule whose body is a closure that gets the number of the run, from 1.
private struct Step: StatefulRule {
    typealias Value = Int

    let label: String
    let log: Log
    let body: (Step, Int) -> Void

    mutating func updateValue() {
        body(self, log.run(label))
    }

    func store(_ new: Int) { value = new }
}

private func rule(_ log: Log, _ label: String, _ body: @escaping (Step, Int) -> Void) -> Attribute<Int> {
    Attribute(Step(label: label, log: log, body: body))
}

/// Stores 100 plus its input, and then cancels in the runs that `cancels` names.
private func canceller(
    _ log: Log,
    _ label: String,
    _ input: Attribute<Int>,
    cancels: @escaping (Int) -> Bool = { $0 == 2 }
) -> Attribute<Int> {
    rule(log, label) { step, n in
        log.seen.append("\(label) starts \(__OAGGraphUpdateWasCancelled())")
        step.store(100 + input.value)
        if cancels(n) { __OAGGraphCancelUpdate() }
    }
}

private func isDirty(_ attribute: Attribute<Int>) -> Bool {
    attribute.valueState.contains(.dirty)
}

/// A graph and an applied subgraph.
private func scene(_ body: (Graph, Subgraph, Log) -> Void) {
    let graph = Graph()
    let subgraph = Subgraph(graph: graph)
    subgraph.apply { body(graph, subgraph, Log()) }
    withExtendedLifetime((graph, subgraph)) {}
}

@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag))
struct UpdateCancellationTests {
    @Test
    func aCancelledRunKeepsItsStoresAndItsNews() {
        scene { _, _, log in
            let before = Attribute(value: 1)
            let after = Attribute(value: 1)
            let asked = Attribute(value: 1)
            let a = rule(log, "a") { step, n in
                let first = before.changedValue()
                step.store(first.value)
                if n == 2 { __OAGGraphCancelUpdate() }
                let second = after.changedValue()
                let any = Graph.anyInputsChanged(excluding: [before.identifier, after.identifier])
                log.seen.append("\(first.changed) \(second.changed) \(any)")
                step.store(first.value + second.value + asked.value)
            }
            #expect(a.value == 3)
            before.value = 2
            after.value = 2
            asked.value = 2
            #expect(a.value == 6)
            #expect(isDirty(a))
            #expect(a.value == 6)
            #expect(!isDirty(a))
            #expect(log.runs["a"] == 3)
            #expect(log.seen == ["true true false", "true true true", "true true true"])
        }
    }

    @Test
    func aFirstRunMayBeCancelled() {
        scene { _, _, log in
            let a = canceller(log, "a", Attribute(value: 1), cancels: { $0 == 1 })
            #expect(a.value == 101)
            #expect(isDirty(a))
            #expect(a.value == 101)
            #expect(!isDirty(a))
            #expect(log.runs["a"] == 2)
            #expect(log.seen == ["a starts false", "a starts false"])
        }
    }

    @Test
    func anInputCancelledInARunningRuleCancelsIt() {
        scene { _, _, log in
            let input = Attribute(value: 1)
            let first = canceller(log, "first", input, cancels: { $0 == 1 })
            let second = canceller(log, "second", input, cancels: { _ in false })
            let outer = rule(log, "outer") { step, _ in
                let sum = first.value
                log.seen.append("outer \(__OAGGraphUpdateWasCancelled())")
                step.store(sum + second.value)
                log.seen.append("outer \(__OAGGraphUpdateWasCancelled())")
            }
            #expect(outer.value == 202)
            #expect(log.seen == ["first starts false", "outer true", "second starts false", "outer true"])
            #expect(isDirty(outer))
            #expect(isDirty(first))
            #expect(!isDirty(second))
        }
    }

    // The latest run did not read the input, so only anyInputsChanged brings it up to date.
    @Test
    func anInputCancelledByAnyInputsChangedCancelsTheRule() {
        scene { _, _, log in
            let input = Attribute(value: 1)
            let inner = canceller(log, "inner", input)
            let trigger = Attribute(value: 1)
            let outer = rule(log, "outer") { step, n in
                let value = trigger.value
                if n == 1 { step.store(value + inner.value) }
                if n == 3 {
                    let changed = Graph.anyInputsChanged(excluding: [])
                    log.seen.append("outer \(changed) \(__OAGGraphUpdateWasCancelled())")
                }
            }
            #expect(outer.value == 102)
            trigger.value = 2
            _ = outer.value
            trigger.value = 3
            inner.identifier.invalidateValue()
            _ = outer.value
            #expect(log.seen.suffix(2) == ["inner starts false", "outer true true"])
            #expect(isDirty(outer))
        }
    }

    @Test
    func aCancelInACallbackCancelsTheRunningRule() {
        scene { _, _, log in
            let other = Attribute(value: 7)
            let a = rule(log, "a") { step, n in
                if n == 1 {
                    AnyRuleContext(attribute: other.identifier).update { __OAGGraphCancelUpdate() }
                    log.seen.append("\(__OAGGraphUpdateWasCancelled())")
                }
                step.store(n)
            }
            #expect(a.value == 1)
            #expect(isDirty(a))
            #expect(log.seen == ["true"])
        }
    }

    @Test
    func aCallbackOutsideAnyRuleIsAnUpdate() {
        scene { _, _, log in
            let a = canceller(log, "a", Attribute(value: 1), cancels: { _ in false })
            #expect(a.value == 101)
            var seen: [Bool] = []
            AnyRuleContext(attribute: a.identifier).update {
                seen.append(__OAGGraphUpdateWasCancelled())
                __OAGGraphCancelUpdate()
                seen.append(__OAGGraphUpdateWasCancelled())
            }
            AnyRuleContext(attribute: a.identifier).update { seen.append(__OAGGraphUpdateWasCancelled()) }
            #expect(seen == [false, true, false])
            #expect(!isDirty(a))
        }
    }

    @Test
    func cancelIfNeededCancelsPastTheDeadline() {
        scene { graph, _, log in
            let input = Attribute(value: 0)
            let a = rule(log, "a") { step, n in
                let base = input.value
                log.seen.append("\(__OAGGraphCancelUpdateIfNeeded()) \(__OAGGraphUpdateWasCancelled())")
                if n == 2 {
                    __OAGGraphCancelUpdate()
                    log.seen.append("\(__OAGGraphCancelUpdateIfNeeded())")
                }
                step.store(base + n)
            }
            #expect(graph.withDeadline(1) { a.value } == 1)
            #expect(isDirty(a))
            #expect(a.value == 2)
            #expect(log.seen == ["true true", "false false", "true"])
        }
    }

    @Test
    func theBodyAsksWhetherItsUpdateWasCancelled() {
        scene { _, _, log in
            let a = rule(log, "a") { step, _ in
                log.seen.append("\(step.updateWasCancelled)")
                __OAGGraphCancelUpdate()
                log.seen.append("\(step.updateWasCancelled)")
                step.store(1)
            }
            #expect(a.value == 1)
            #expect(log.seen == ["false", "true"])
        }
    }

    @Test
    func aMainThreadHandlerOnAnotherThreadCancelsTheRule() {
        scene { graph, _, log in
            let a = canceller(log, "a", Attribute(value: 1), cancels: { $0 == 1 })
            graph.withMainThreadHandler({ work in
                runOnAnotherThread(work)
            }, do: { #expect(a.value == 101) })
            #expect(isDirty(a))
        }
    }

    @Test
    func anotherThreadReadsTheOldOrStoredValueDuringACancelledRun() {
        scene { _, _, log in
            let input = Attribute(value: 1)
            let a = rule(log, "a") { step, n in
                step.store(100 + input.value)
                if n == 2 {
                    __OAGGraphCancelUpdate()
                    let me = AnyAttribute.current!.unsafeCast(to: Int.self)
                    runOnAnotherThread { log.seen.append("\(me.value)") }
                }
            }
            #expect(a.value == 101)
            input.value = 2
            #expect(a.value == 102)
            #expect(log.seen == ["102"])
            #expect(isDirty(a))
        }
    }

    @Test
    func aCancelledRunMayInvalidateItsOwnSubgraph() {
        scene { graph, _, log in
            let doomed = Subgraph(graph: graph)
            let a = doomed.apply {
                rule(log, "a") { step, _ in
                    step.store(1)
                    doomed.invalidate()
                    __OAGGraphCancelUpdate()
                }
            }
            #expect(a.value == 1)
            #expect(log.runs["a"] == 1)
            withExtendedLifetime(doomed) {}
        }
    }

    @Test
    func aSourceMovedInACancelledRunIsStillNews() {
        scene { _, _, log in
            let first = Attribute(value: 1)
            let second = Attribute(value: 2)
            let indirect = IndirectAttribute(source: first)
            let a = rule(log, "a") { step, n in
                log.seen.append("\(indirect.attribute.changedValue().changed)")
                if n == 2 {
                    indirect.source = second
                    log.seen.append("\(indirect.attribute.changedValue().changed)")
                    __OAGGraphCancelUpdate()
                }
                step.store(n)
            }
            #expect(a.value == 1)
            first.value = 3
            #expect(a.value == 2)
            #expect(a.value == 3)
            #expect(log.seen.last == "true")
        }
    }

    @Test(arguments: [0, 1, 2])
    func theCallsAbortOutsideAnUpdate(_ call: Int) async {
        await #expect(processExitsWith: .failure) { [call] in
            switch call {
            case 0: __OAGGraphCancelUpdate()
            case 1: _ = __OAGGraphCancelUpdateIfNeeded()
            default: _ = __OAGGraphUpdateWasCancelled()
            }
        }
    }

    @Test
    func theCallsAbortOnAThreadThatRunsNoUpdate() async {
        await #expect(processExitsWith: .failure) {
            scene { _, _, log in
                let a = rule(log, "a") { step, _ in
                    runOnAnotherThread { __OAGGraphCancelUpdate() }
                    step.store(1)
                }
                _ = a.value
            }
        }
    }
}
