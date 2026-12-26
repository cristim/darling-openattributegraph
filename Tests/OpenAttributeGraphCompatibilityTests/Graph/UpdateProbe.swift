//
//  CancelProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements of cancelled updates and deadlines only, never for a pull request: prints "PROBE <question> <value>",
//  asserts nothing. To run it, commit it as Graph/UpdateProbe.swift on a probe/* branch: probe.sh runs each g_ test in
//  its own process. A missing last line means an abort or the alarm: that is a result.
//  The C signatures are not in any public header, so they are guesses: read the q00 lines first. The graph is always
//  passed, which a function without parameters ignores.

import Foundation
import Testing

private typealias Handle = UnsafeMutableRawPointer

private func probe(_ name: String, _ value: Any) {
    print("PROBE \(name) \(value)")
    fflush(stdout)
}

private func symbol<T>(_ name: String, _: T.Type) -> T {
    guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else {
        probe("missing", name)
        fatalError("missing symbol")
    }
    return unsafeBitCast(address, to: T.self)
}

private func handle(_ graph: Graph) -> Handle { Unmanaged.passUnretained(graph).toOpaque() }

// The graph that the C calls are given.
private var target: Handle!

private func cancel() {
    typealias F = @convention(c) (Handle) -> Void
    symbol("AGGraphCancelUpdate", F.self)(target)
}

private func cancelIfNeeded() -> Bool {
    typealias F = @convention(c) (Handle) -> Bool
    return symbol("AGGraphCancelUpdateIfNeeded", F.self)(target)
}

private func wasCancelled() -> Bool {
    typealias F = @convention(c) (Handle) -> Bool
    return symbol("AGGraphUpdateWasCancelled", F.self)(target)
}

private func anyChanged() -> Bool {
    typealias F = @convention(c) (UnsafePointer<UInt32>, Int) -> Bool
    var none: UInt32 = 0
    return symbol("AGGraphAnyInputsChanged", F.self)(&none, 0)
}

private func setDeadline(_ value: UInt64, _ graph: Handle? = nil) {
    typealias F = @convention(c) (Handle, UInt64) -> Void
    symbol("AGGraphSetDeadline", F.self)(graph ?? target, value)
}

private func deadline(_ graph: Handle? = nil) -> UInt64 {
    typealias F = @convention(c) (Handle) -> UInt64
    return symbol("AGGraphGetDeadline", F.self)(graph ?? target)
}

private func passed() -> Bool {
    typealias F = @convention(c) (Handle) -> Bool
    return symbol("AGGraphHasDeadlinePassed", F.self)(target)
}

private func now() -> UInt64 {
    #if canImport(Darwin)
    mach_absolute_time()
    #else
    DispatchTime.now().uptimeNanoseconds
    #endif
}

private let farAway: UInt64 = 1 << 62

// MARK: - Rules

private var runs: [String: Int] = [:]

/// A stateful rule whose body is a closure; `n` counts its runs from 1.
private struct Step: StatefulRule {
    typealias Value = Int

    let question: String
    let label: String
    let body: (Step, Int) -> Void

    mutating func updateValue() {
        let n = (runs[label] ?? 0) + 1
        runs[label] = n
        probe("\(question).run", "\(label)#\(n) had=\(old) wasCancelled=\(wasCancelled()) modified=\(AnyAttribute.currentWasModified)")
        body(self, n)
        probe("\(question).end", "\(label)#\(n) value=\(old) wasCancelled=\(wasCancelled())")
    }

    var old: String { hasValue ? "\(value)" : "none" }

    func store(_ new: Int) { value = new }
}

/// Has an initial value, and cancels in its first run.
private struct Initial: StatefulRule {
    typealias Value = Int

    static var initialValue: Int? { 5 }
    let source: Attribute<Int>

    mutating func updateValue() {
        let n = (runs["a"] ?? 0) + 1
        runs["a"] = n
        probe("q04.run", "a#\(n) had=\(hasValue ? "\(value)" : "none") modified=\(AnyAttribute.currentWasModified)")
        let read = source.value
        if n == 1 { cancel() }
        value = 100 + read
    }
}

private func rule(_ question: String, _ label: String, _ body: @escaping (Step, Int) -> Void) -> Attribute<Int> {
    Attribute(Step(question: question, label: label, body: body))
}

/// Stores its input, and cancels before or after that in the runs that `cancels` names.
private enum Store { case before, after, never }

private func canceller(
    _ question: String,
    _ label: String,
    _ input: Attribute<Int>,
    store: Store = .after,
    cancels: @escaping (Int) -> Bool = { $0 == 2 }
) -> Attribute<Int> {
    rule(question, label) { step, n in
        let (read, changed) = input.changedValue()
        probe("\(question).input", "\(label)#\(n) \(read) changed=\(changed) any=\(anyChanged())")
        if store == .before { step.store(100 + read) }
        if cancels(n) {
            cancel()
            probe("\(question).cancelled", "\(label)#\(n) wasCancelled=\(wasCancelled()) value=\(step.old)")
        }
        if store == .after || (store == .never && !cancels(n)) { step.store(100 + read) }
    }
}

private func state(_ question: String, _ label: String, _ attribute: Attribute<Int>) {
    probe("\(question).state", "\(label) state=\(attribute.valueState.rawValue) hasValue=\(attribute.hasValue) runs=\(runs[label] ?? 0)")
}

private func read(_ question: String, _ label: String, _ attribute: Attribute<Int>) {
    probe("\(question).reading", label)
    let (value, changed) = attribute.changedValue()
    probe("\(question).read", "\(label) value=\(value) changed=\(changed)")
    state(question, label, attribute)
}

private func onThread(_ question: String, _ body: @escaping () -> Void) {
    let done = DispatchSemaphore(value: 0)
    Thread { body(); done.signal() }.start()
    if done.wait(timeout: .now() + 5) == .timedOut { probe("\(question).thread", "blocked for 5 s") }
}

/// A graph and an applied subgraph, under an alarm.
private func scene(_ body: (Graph, Subgraph) -> Void) {
    alarm(20)
    let graph = Graph()
    let subgraph = Subgraph(graph: graph)
    target = handle(graph)
    subgraph.apply { body(graph, subgraph) }
    withExtendedLifetime((graph, subgraph)) {}
}

/// A canceller with a value, its input changed, read while cancelling and twice afterwards.
private func cancelThenReread(_ question: String, store: Store) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = canceller(question, "a", input, store: store)
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
        read(question, "a", a)
        read(question, "a", a)
    }
}

/// `inner` cancels in its second run; `outer` reads it and stores ten times what it read.
private func chain(_ question: String, outerFirst: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let inner = canceller(question, "inner", input)
        let outer = rule(question, "outer") { step, n in
            let (read, changed) = inner.changedValue()
            probe("\(question).got", "outer#\(n) \(read) changed=\(changed) wasCancelled=\(wasCancelled())")
            step.store(10 * read)
        }
        if outerFirst { read(question, "outer", outer) } else { read(question, "inner", inner) }
        input.value = 2
        read(question, "outer", outer)
        state(question, "inner", inner)
        read(question, "outer", outer)
        state(question, "inner", inner)
    }
}

/// The deadline `value` during one read of a rule that has a value and asks to be cancelled if needed.
private func ifNeeded(_ question: String, _ value: @escaping () -> UInt64) {
    scene { graph, _ in
        let input = Attribute(value: 1)
        let a = rule(question, "a") { step, n in
            let read = input.value
            probe("\(question).before", "passed=\(passed()) deadline=\(deadline())")
            let first = cancelIfNeeded()
            probe("\(question).ifNeeded", "first=\(first) second=\(cancelIfNeeded()) wasCancelled=\(wasCancelled()) passed=\(passed())")
            step.store(100 + read)
        }
        read(question, "a", a)
        input.value = 2
        let d = value()
        probe("\(question).set", d)
        graph.withDeadline(d) { read(question, "a", a) }
        probe("\(question).after", "deadline=\(deadline())")
        read(question, "a", a)
    }
}

/// Case C1: a subgraph invalidated by the rule holds an attribute whose destroy() takes the rule's value.
private struct Taker: StatefulRule, ObservedAttribute {
    typealias Value = Int

    let take: () -> Void

    mutating func updateValue() { value = 1 }
    mutating func destroy() { take() }
}

private func valueTaken(_ question: String, cancels: Bool) {
    scene { graph, subgraph in
        let input = Attribute(value: 1)
        let doomed = Subgraph(graph: graph)
        var a: Attribute<Int>!
        let taker = doomed.apply {
            Attribute(Taker(take: {
                probe("\(question).destroy", "invalidating a")
                a.invalidateValue()
                probe("\(question).destroy", "a hasValue=\(a.hasValue)")
            }))
        }
        a = rule(question, "a") { step, n in
            let read = input.value
            if n == 2 {
                doomed.invalidate()
                if cancels { cancel() }
            }
            step.store(40 + read)
        }
        probe("\(question).taker", taker.value)
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
        read(question, "a", a)
        withExtendedLifetime((subgraph, doomed)) {}
    }
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    // q00: are the guesses about the calls right.
    @Test func g_q00_outside() {
        scene { _, _ in
            probe("q00.outside", "wasCancelled=\(wasCancelled()) deadline=\(deadline()) passed=\(passed()) now=\(now())")
            probe("q00.ifNeeded", cancelIfNeeded())
            cancel()
            probe("q00.cancel", "returned wasCancelled=\(wasCancelled())")
        }
    }

    @Test func g_q00_noArgument() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = rule("q00n", "a") { step, n in
                step.store(input.value)
                if n == 2 {
                    typealias V = @convention(c) () -> Void
                    typealias B = @convention(c) () -> Bool
                    probe("q00n.before", symbol("AGGraphUpdateWasCancelled", B.self)())
                    symbol("AGGraphCancelUpdate", V.self)()
                    probe("q00n.after", symbol("AGGraphUpdateWasCancelled", B.self)())
                }
            }
            read("q00n", "a", a)
            input.value = 2
            read("q00n", "a", a)
        }
    }

    // q01, q02: what a cancelled rule with a value leaves, what a strong read returns, and whether it runs again.
    @Test func g_q01_storeAfter() { cancelThenReread("q01a", store: .after) }
    @Test func g_q01_storeBefore() { cancelThenReread("q01b", store: .before) }
    @Test func g_q01_noStore() { cancelThenReread("q01n", store: .never) }

    // q03: a rule without a value.
    @Test func g_q03_first() {
        scene { _, _ in
            let a = canceller("q03", "a", Attribute(value: 1), cancels: { $0 == 1 })
            read("q03", "a", a)
            read("q03", "a", a)
        }
    }

    @Test func g_q03_firstNoStore() {
        scene { _, _ in
            let a = canceller("q03n", "a", Attribute(value: 1), store: .never, cancels: { $0 == 1 })
            state("q03n", "a", a)
            read("q03n", "a", a)
        }
    }

    // q04: an initial value and a cancelled first run.
    @Test func g_q04_initialValue() {
        scene { _, _ in
            let a = Attribute(Initial(source: Attribute(value: 1)))
            state("q04", "a", a)
            read("q04", "a", a)
            read("q04", "a", a)
            read("q04", "a", a)
        }
    }

    // q05: how long wasCancelled lasts, and who sees it (the run lines carry it too).
    @Test func g_q05_lifetime() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = canceller("q05", "a", input)
            let other = rule("q05", "other") { step, _ in step.store(input.value) }
            read("q05", "a", a)
            input.value = 2
            read("q05", "a", a)
            probe("q05.outsideAfter", wasCancelled())
            read("q05", "other", other)
            AnyRuleContext(attribute: a.identifier).update { probe("q05.callback", wasCancelled()) }
            read("q05", "a", a)
            input.value = 3
            read("q05", "a", a)
        }
    }

    // q06: an inner rule cancels. Is the outer one cancelled, is its store kept, does it run again.
    @Test func g_q06_outerWithValue() { chain("q06v", outerFirst: true) }
    @Test func g_q06_outerNew() { chain("q06n", outerFirst: false) }

    // q07: after a cancellation, is a stale input still evaluated.
    @Test func g_q07_cancelBeforeRead() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let inner = canceller("q07", "inner", input, cancels: { _ in false })
            let outer = rule("q07", "outer") { step, n in
                if n == 2 { cancel() }
                step.store(10 * inner.value)
            }
            read("q07", "outer", outer)
            input.value = 2
            read("q07", "outer", outer)
            state("q07", "inner", inner)
            read("q07", "outer", outer)
        }
    }

    // q08: an outer rule cancels after its input was evaluated.
    @Test func g_q08_cancelAfterRead() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let inner = canceller("q08", "inner", input, cancels: { _ in false })
            let outer = rule("q08", "outer") { step, n in
                let v = inner.value
                if n == 2 { cancel() }
                step.store(10 * v)
            }
            read("q08", "outer", outer)
            input.value = 2
            read("q08", "outer", outer)
            state("q08", "inner", inner)
        }
    }

    // q09: a second stale input read after the first one was cancelled.
    @Test func g_q09_sibling() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let first = canceller("q09", "first", input)
            let second = canceller("q09", "second", input, cancels: { _ in false })
            let outer = rule("q09", "outer") { step, _ in
                let a = first.value
                probe("q09.between", "wasCancelled=\(wasCancelled())")
                step.store(a + second.value)
            }
            read("q09", "outer", outer)
            input.value = 2
            read("q09", "outer", outer)
            state("q09", "second", second)
            read("q09", "outer", outer)
        }
    }

    // q10: are the inputs read before and after the cancel news to the next run.
    @Test func g_q10_inputs() {
        scene { _, _ in
            let x = Attribute(value: 1), y = Attribute(value: 1), z = Attribute(value: 1)
            let a = rule("q10", "a") { step, n in
                let first = x.changedValue()
                if n == 2 { cancel() }
                let second = y.changedValue()
                probe("q10.changed", "#\(n) x=\(first.changed) y=\(second.changed) any=\(anyChanged())")
                if n != 2 || y.value > 0 { step.store(first.value + second.value) }
                if n == 1 { _ = z.value }
            }
            read("q10", "a", a)
            x.value = 2
            y.value = 2
            read("q10", "a", a)
            read("q10", "a", a)
            y.value = 3
            read("q10", "a", a)
        }
    }

    // q11: a reader of the cancelled rule that is itself only read from outside, and a second reader that was not.
    @Test func g_q11_readers() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = canceller("q11", "a", input, cancels: { $0 == 2 || $0 == 3 })
            func reader(_ label: String) -> Attribute<Int> {
                rule("q11", label) { step, _ in
                    let (v, changed) = a.changedValue()
                    probe("q11.got", "\(label) \(v) changed=\(changed)")
                    step.store(v)
                }
            }
            let r = reader("r"), s = reader("s")
            read("q11", "r", r)
            read("q11", "s", s)
            input.value = 2
            read("q11", "r", r)
            state("q11", "a", a)
            state("q11", "s", s)
            read("q11", "r", r)
            read("q11", "s", s)
        }
    }

    // q12: values set after the cancel.
    @Test func g_q12_setInput() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = canceller("q12i", "a", input)
            read("q12i", "a", a)
            input.value = 2
            read("q12i", "a", a)
            input.value = 1
            read("q12i", "a", a)
        }
    }

    @Test func g_q12_setRule() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = canceller("q12r", "a", input)
            read("q12r", "a", a)
            input.value = 2
            read("q12r", "a", a)
            a.value = 50
            state("q12r", "a", a)
            read("q12r", "a", a)
        }
    }

    // q13: the calls from another thread while a rule runs here.
    @Test func g_q13_otherThread() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = rule("q13", "a") { step, n in
                let v = input.value
                if n == 2 {
                    onThread("q13") {
                        probe("q13.there", "before wasCancelled=\(wasCancelled())")
                        cancel()
                        probe("q13.there", "after wasCancelled=\(wasCancelled())")
                    }
                    probe("q13.here", wasCancelled())
                }
                step.store(100 + v)
            }
            read("q13", "a", a)
            input.value = 2
            read("q13", "a", a)
            read("q13", "a", a)
        }
    }

    // q14: a cancel outside any update does not stick to the next one.
    @Test func g_q14_outside() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = canceller("q14", "a", input, cancels: { _ in false })
            read("q14", "a", a)
            cancel()
            input.value = 2
            read("q14", "a", a)
        }
    }

    // q15: a subgraph update with three dirty flagged rules, of which one cancels.
    @Test func g_q15_subgraphUpdate() {
        scene { _, subgraph in
            let input = Attribute(value: 1)
            let all = ["a", "b", "c"].map { label in
                canceller("q15", label, input, cancels: { label == "b" && $0 == 2 })
            }
            for attribute in all {
                attribute.flags = AnyAttribute.Flags(rawValue: 1)
                _ = attribute.value
            }
            input.value = 2
            for pass in 1 ... 2 {
                probe("q15.update", pass)
                subgraph.update(flags: AnyAttribute.Flags(rawValue: 1))
                for (label, attribute) in zip(["a", "b", "c"], all) { state("q15", label, attribute) }
                probe("q15.dirty", subgraph.isDirty(flags: AnyAttribute.Flags(rawValue: 1)))
            }
        }
    }

    // q16: a cancel inside an update callback for another attribute, inside a rule.
    @Test func g_q16_inCallback() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let other = Attribute(value: 7)
            let a = rule("q16", "a") { step, n in
                let v = input.value
                if n == 2 {
                    AnyRuleContext(attribute: other.identifier).update {
                        cancel()
                        probe("q16.inside", wasCancelled())
                    }
                    probe("q16.outside", wasCancelled())
                }
                step.store(100 + v)
            }
            read("q16", "a", a)
            input.value = 2
            read("q16", "a", a)
            state("q16", "other", other)
            read("q16", "a", a)
        }
    }

    // q17: the inner rule that cancels is in another graph.
    @Test func g_q17_otherGraph() {
        scene { _, _ in
            let otherGraph = Graph()
            let otherSubgraph = Subgraph(graph: otherGraph)
            var input: Attribute<Int>!
            var inner: Attribute<Int>!
            otherSubgraph.apply {
                input = Attribute(value: 1)
                inner = canceller("q17", "inner", input)
            }
            let outer = rule("q17", "outer") { step, _ in
                let v = inner.value
                probe("q17.got", "\(v) wasCancelled=\(wasCancelled())")
                step.store(10 * v)
            }
            read("q17", "inner", inner)
            let trigger = Attribute(value: 0)
            let above = rule("q17", "above") { step, _ in step.store(outer.value + trigger.value) }
            read("q17", "above", above)
            input.value = 2
            trigger.value = 1
            read("q17", "above", above)
            state("q17", "outer", outer)
            state("q17", "inner", inner)
            read("q17", "above", above)
            withExtendedLifetime((otherGraph, otherSubgraph)) {}
        }
    }

    // q18: the deadline as a value.
    @Test func g_q18_values() {
        scene { _, _ in
            probe("q18.initial", deadline())
            for d: UInt64 in [0, 1, now() + farAway, .max, 12345] {
                setDeadline(d)
                probe("q18.set", "\(d) get=\(deadline()) passedOutside=\(passed())")
            }
            let input = Attribute(value: 1)
            let a = rule("q18", "a") { step, _ in
                probe("q18.inside", "get=\(deadline()) passed=\(passed())")
                step.store(input.value)
            }
            read("q18", "a", a)
            probe("q18.afterUpdate", deadline())
        }
    }

    // q19, q20: cancel if needed, with a deadline in the past, now, in the future and none.
    @Test func g_q19_zero() { ifNeeded("q19z", { 0 }) }
    @Test func g_q19_one() { ifNeeded("q19o", { 1 }) }
    @Test func g_q19_past() { ifNeeded("q19p", { now() - 1_000_000 }) }
    @Test func g_q19_now() { ifNeeded("q19n", { now() }) }
    @Test func g_q19_future() { ifNeeded("q19f", { now() + farAway }) }
    @Test func g_q19_max() { ifNeeded("q19m", { .max }) }

    @Test func g_q20_afterCancel() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = rule("q20", "a") { step, n in
                let v = input.value
                if n == 2 {
                    cancel()
                    probe("q20.ifNeeded", "\(cancelIfNeeded()) passed=\(passed())")
                }
                step.store(100 + v)
            }
            read("q20", "a", a)
            input.value = 2
            read("q20", "a", a)
        }
    }

    // q21: nested withDeadline.
    @Test func g_q21_nesting() {
        scene { graph, _ in
            graph.withDeadline(1000) {
                probe("q21.outer", deadline())
                graph.withDeadline(2000) { probe("q21.later", deadline()) }
                probe("q21.back", deadline())
                graph.withDeadline(500) { probe("q21.earlier", deadline()) }
                setDeadline(3000)
                probe("q21.setInside", deadline())
            }
            probe("q21.done", deadline())
        }
    }

    // q22: the deadline when an update ends, and whether "passed" sticks once it is moved away.
    @Test func g_q22_afterUpdate() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = rule("q22", "a") { step, n in
                let v = input.value
                probe("q22.first", "get=\(deadline()) passed=\(passed())")
                if n == 2 {
                    setDeadline(now() + farAway)
                    probe("q22.moved", "passed=\(passed()) ifNeeded=\(cancelIfNeeded())")
                }
                step.store(100 + v)
            }
            read("q22", "a", a)
            setDeadline(1)
            input.value = 2
            read("q22", "a", a)
            probe("q22.after", deadline())
            setDeadline(1)
            input.value = 3
            read("q22", "a", a)
            probe("q22.after", deadline())
        }
    }

    // q23: whose deadline it is.
    @Test func g_q23_graphs() {
        scene { graph, _ in
            let shared = Graph(shared: graph)
            let other = Graph()
            setDeadline(1)
            probe("q23.values", "own=\(deadline()) shared=\(deadline(handle(shared))) other=\(deadline(handle(other)))")
            let input = Attribute(value: 1)
            let a = rule("q23", "a") { step, _ in
                probe("q23.inside", "passed=\(passed())")
                target = handle(other)
                probe("q23.askingOther", "passed=\(passed())")
                target = handle(graph)
                step.store(input.value)
            }
            read("q23", "a", a)
            withExtendedLifetime((shared, other)) {}
        }
    }

    // q24: a passed deadline and no call that asks about it.
    @Test func g_q24_passedAlone() {
        scene { graph, subgraph in
            let input = Attribute(value: 1)
            let inner = canceller("q24", "inner", input, cancels: { _ in false })
            let outer = rule("q24", "outer") { step, _ in step.store(10 * inner.value) }
            outer.flags = AnyAttribute.Flags(rawValue: 1)
            read("q24", "outer", outer)
            input.value = 2
            graph.withDeadline(1) { read("q24", "outer", outer) }
            state("q24", "inner", inner)
            input.value = 3
            graph.withDeadline(1) { subgraph.update(flags: AnyAttribute.Flags(rawValue: 1)) }
            state("q24", "outer", outer)
            state("q24", "inner", inner)
        }
    }

    // q25: case C1, and its control without the cancel.
    @Test func g_q25_valueTaken() { valueTaken("q25", cancels: true) }
    @Test func g_q25_control() { valueTaken("q25c", cancels: false) }

    // q26: a rule run through a main thread handler, on this thread and on another.
    @Test func g_q26_handlerHere() {
        scene { graph, _ in
            let input = Attribute(value: 1)
            let a = canceller("q26h", "a", input)
            read("q26h", "a", a)
            input.value = 2
            graph.withMainThreadHandler({ work in work() }, do: { read("q26h", "a", a) })
            read("q26h", "a", a)
        }
    }

    @Test func g_q26_handlerThere() {
        scene { graph, _ in
            let input = Attribute(value: 1)
            let a = canceller("q26t", "a", input)
            read("q26t", "a", a)
            input.value = 2
            graph.withMainThreadHandler({ work in
                withoutActuallyEscaping(work) { work in onThread("q26t") { work() } }
            }, do: { read("q26t", "a", a) })
            read("q26t", "a", a)
        }
    }

    // q27: a reader evaluated by the rule it reads, which then cancels (a cycle: may abort).
    @Test func g_q27_readerInside() {
        scene { _, _ in
            let input = Attribute(value: 1)
            var reader: Attribute<Int>?
            let a = rule("q27", "a") { step, n in
                let v = input.value
                if let reader { probe("q27.inside", reader.value) }
                if n == 2 { cancel() }
                step.store(100 + v)
            }
            read("q27", "a", a)
            let r = rule("q27", "r") { step, _ in step.store(a.value) }
            read("q27", "r", r)
            reader = r
            input.value = 2
            read("q27", "a", a)
            state("q27", "r", r)
            read("q27", "r", r)
        }
    }
}
