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

private let bit = AnyAttribute.Flags(rawValue: 1)

private func flagged(_ attributes: [Attribute<Int>]) {
    for attribute in attributes {
        attribute.flags = bit
        _ = attribute.value
    }
}

/// `outer` reads `a` (of `ext`) and `b`; the second run of `b` sets `ext`. With `cancels`, `outer` cancels its second run.
private func setWhileInputsRun(_ question: String, cancels: Bool) {
    scene { _, _ in
        let ext = Attribute(value: 1)
        let input = Attribute(value: 1)
        let a = rule(question, "a") { step, _ in step.store(10 * ext.value) }
        let b = rule(question, "b") { step, n in
            step.store(input.value)
            if n == 3 { probe("\(question).set", ext.setValue(9)) }
        }
        let outer = rule(question, "outer") { step, n in
            step.store(a.value + b.value)
            if cancels, n == 2 { cancel() }
        }
        read(question, "outer", outer)
        input.value = 2
        read(question, "outer", outer)
        input.value = 3
        read(question, "outer", outer)
        state(question, "a", a)
        read(question, "outer", outer)
    }
}

/// A subgraph update in which a rule visited later sets the input of one visited before.
private func setInSubgraphUpdate(_ question: String, cancels: Bool) {
    scene { _, subgraph in
        let ext = Attribute(value: 1)
        let input = Attribute(value: 1)
        let setter = rule(question, "setter") { step, n in
            step.store(input.value)
            if n == 2 { probe("\(question).set", ext.setValue(9)) }
        }
        let canceller = canceller(question, "canceller", input, cancels: { cancels && $0 == 2 })
        let early = rule(question, "early") { step, _ in step.store(ext.value + input.value) }
        let all = [("setter", setter), ("canceller", canceller), ("early", early)]
        flagged(all.map(\.1))
        input.value = 2
        for pass in 1 ... 2 {
            probe("\(question).update", pass)
            subgraph.update(flags: bit)
            for (label, attribute) in all { state(question, label, attribute) }
            probe("\(question).dirty", subgraph.isDirty(flags: bit))
        }
    }
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    @Test func g_u1_cancelled() { setWhileInputsRun("u1c", cancels: true) }
    @Test func g_u1_plain() { setWhileInputsRun("u1p", cancels: false) }
    @Test func g_u2_cancelled() { setInSubgraphUpdate("u2c", cancels: true) }
    @Test func g_u2_plain() { setInSubgraphUpdate("u2p", cancels: false) }

    // u3: an input's run reads for the rule that waits for it.
    @Test func g_u3_readForOuter() {
        scene { _, _ in
            let ext = Attribute(value: 1)
            let input = Attribute(value: 1)
            var outer: Attribute<Int>!
            let b = rule("u3", "b") { step, n in
                step.store(input.value)
                if n == 2 { probe("u3.for", AnyRuleContext(attribute: outer.identifier)[ext]) }
            }
            outer = rule("u3", "outer") { step, _ in
                _ = b.value
                let (value, changed) = ext.changedValue()
                probe("u3.ext", "\(value) changed=\(changed)")
                step.store(value)
            }
            read("u3", "outer", outer)
            ext.value = 2
            input.value = 2
            read("u3", "outer", outer)
        }
    }

    // u4: an input's run invalidates the subgraph of another input that is still to come.
    @Test func g_u4_invalidated() {
        scene { graph, _ in
            let input = Attribute(value: 1)
            let child = Subgraph(graph: graph)
            var gone = false
            let host = rule("u4", "host") { step, n in
                step.store(input.value)
                if n == 2 {
                    gone = true
                    child.invalidate()
                }
            }
            let c = child.apply { rule("u4", "c") { step, _ in step.store(100 + input.value) } }
            let outer = rule("u4", "outer") { step, _ in
                let first = host.value
                step.store(gone ? first : first + c.value)
            }
            read("u4", "outer", outer)
            input.value = 2
            read("u4", "outer", outer)
            probe("u4.runs", "c=\(runs["c"] ?? 0)")
            withExtendedLifetime(child) {}
        }
    }

    // u5: the order in which inputs are updated: by creation or by read.
    @Test func g_u5_order() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let made = ["first", "second", "third"].map { label in canceller("u5", label, input, cancels: { _ in false }) }
            let outer = rule("u5", "outer") { step, _ in step.store(made[1].value + made[2].value + made[0].value) }
            read("u5", "outer", outer)
            input.value = 2
            read("u5", "outer", outer)
        }
    }
}
