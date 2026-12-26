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

/// `outer` reads `flag`, and `a` while the flag is 1. Both change, the flag to 0.
private func gated(_ question: String, flagIsARule: Bool, aFirst: Bool = false) {
    scene { _, _ in
        let gate = Attribute(value: 1)
        let flag = flagIsARule ? rule(question, "flag") { step, _ in step.store(gate.value) } : gate
        let input = Attribute(value: 1)
        let a = canceller(question, "a", input, cancels: { _ in false })
        let outer = rule(question, "outer") { step, n in
            if aFirst, n == 1 { _ = a.value }
            step.store(flag.value == 1 ? a.value : 0)
        }
        read(question, "outer", outer)
        gate.value = 0
        input.value = 2
        read(question, "outer", outer)
        state(question, "a", a)
        input.value = 3
        read(question, "outer", outer)
        state(question, "a", a)
    }
}

/// Deadlines on both handles of a shared pair, set in the given order; a rule of each asks.
private func pair(_ question: String, _ own: UInt64, _ other: UInt64, ownFirst: Bool) {
    scene { graph, _ in
        let shared = Graph(shared: graph)
        if ownFirst { setDeadline(own) }
        setDeadline(other, handle(shared))
        if !ownFirst { setDeadline(own) }
        let subgraph = Subgraph(graph: shared)
        let a = rule(question, "a") { step, _ in probe("\(question).own", passed()); step.store(1) }
        let b = subgraph.apply { rule(question, "b") { step, _ in probe("\(question).shared", passed()); step.store(1) } }
        read(question, "a", a)
        read(question, "b", b)
        probe("\(question).values", "own=\(deadline()) shared=\(deadline(handle(shared)))")
        withExtendedLifetime((shared, subgraph)) {}
    }
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    @Test func g_t1_flagExternal() { gated("t1", flagIsARule: false) }
    @Test func g_t2_flagRule() { gated("t2", flagIsARule: true) }
    @Test func g_t3_aFirst() { gated("t3", flagIsARule: true, aFirst: true) }

    @Test func g_t4_ownPastFirst() { pair("t4a", 1, farAway, ownFirst: true) }
    @Test func g_t4_ownPastLast() { pair("t4b", 1, farAway, ownFirst: false) }
    @Test func g_t4_sharedPastFirst() { pair("t4c", farAway, 1, ownFirst: false) }
    @Test func g_t4_sharedPastLast() { pair("t4d", farAway, 1, ownFirst: true) }

    // t5: a first run that is cancelled and has read nothing.
    @Test func g_t5_nothingRead() {
        scene { _, _ in
            let a = rule("t5", "a") { step, n in
                step.store(n)
                if n == 1 { cancel() }
            }
            read("t5", "a", a)
            read("t5", "a", a)
        }
    }
}
