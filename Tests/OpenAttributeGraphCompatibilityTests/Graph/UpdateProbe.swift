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

/// A stale rule with a value, or one without a value, that nobody has read inside `outer` before.
private func fresh(_ question: String, _ label: String, _ input: Attribute<Int>, hasValue: Bool, cancels: Bool = false) -> Attribute<Int> {
    let made = canceller(question, label, input, cancels: { cancels && $0 == (hasValue ? 2 : 1) })
    if hasValue { read(question, label, made) }
    return made
}

/// `outer` has a value and runs again; `first` cancels (or outer itself does), then outer reads `second`.
private func afterCancel(_ question: String, firstCancels: Bool, secondHasValue: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let trigger = Attribute(value: 1)
        let first = fresh(question, "first", input, hasValue: true, cancels: firstCancels)
        let second = fresh(question, "second", input, hasValue: secondHasValue)
        let outer = rule(question, "outer") { step, n in
            var sum = trigger.value
            if n == 2 {
                if firstCancels { sum += first.value } else { cancel() }
                probe("\(question).cancelled", "outer wasCancelled=\(wasCancelled())")
                sum += second.value
                probe("\(question).second", "sum=\(sum) wasCancelled=\(wasCancelled())")
            }
            step.store(sum)
        }
        read(question, "outer", outer)
        input.value = 2
        trigger.value = 2
        read(question, "outer", outer)
        state(question, "first", first)
        state(question, "second", second)
        read(question, "outer", outer)
    }
}

/// `body` runs on another thread while a rule with a value updates.
private func elsewhere(_ question: String, _ body: @escaping () -> Void) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = rule(question, "a") { step, n in
            let v = input.value
            if n == 2 {
                onThread(question) { body(); probe("\(question).there", "returned") }
                probe("\(question).here", wasCancelled())
            }
            step.store(100 + v)
        }
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
        read(question, "a", a)
    }
}

private func setRule(_ question: String, cancels: Bool, stale: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = canceller(question, "a", input, cancels: { cancels && $0 == 2 })
        read(question, "a", a)
        if stale || cancels { input.value = 2 }
        if cancels { read(question, "a", a) }
        probe("\(question).set", a.setValue(50))
        state(question, "a", a)
        read(question, "a", a)
    }
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    // s1: what a rule that runs reads after a cancel, by itself or by an input.
    @Test func g_s1_selfStale() { afterCancel("s1a", firstCancels: false, secondHasValue: true) }
    @Test func g_s1_selfNew() { afterCancel("s1b", firstCancels: false, secondHasValue: false) }
    @Test func g_s1_inputStale() { afterCancel("s1c", firstCancels: true, secondHasValue: true) }
    @Test func g_s1_inputNew() { afterCancel("s1d", firstCancels: true, secondHasValue: false) }

    // s2: calls outside an update, one each.
    @Test func g_s2_wasCancelled() { scene { _, _ in probe("s2.wasCancelled", wasCancelled()) } }
    @Test func g_s2_ifNeeded() { scene { _, _ in probe("s2.ifNeeded", cancelIfNeeded()) } }
    @Test func g_s2_ifNeededPassed() { scene { _, _ in setDeadline(1); probe("s2.ifNeededPassed", cancelIfNeeded()) } }
    @Test func g_s2_cancel() { scene { _, _ in cancel(); probe("s2.cancel", "returned") } }

    // s3: calls in a RuleContext closure with no rule running, and in an onUpdate callback.
    @Test func g_s3_context() {
        scene { _, _ in
            let a = canceller("s3", "a", Attribute(value: 1), cancels: { _ in false })
            read("s3", "a", a)
            AnyRuleContext(attribute: a.identifier).update {
                probe("s3.before", wasCancelled())
                cancel()
                probe("s3.after", wasCancelled())
            }
            read("s3", "a", a)
        }
    }

    // s4: calls from another thread, one each.
    @Test func g_s4_wasCancelled() { elsewhere("s4w") { probe("s4w.there", wasCancelled()) } }
    @Test func g_s4_cancel() { elsewhere("s4c") { cancel() } }
    @Test func g_s4_ifNeeded() { elsewhere("s4i") { probe("s4i.there", cancelIfNeeded()) } }

    // s5: setting the value of a rule from outside: clean, stale, and cancelled.
    @Test func g_s5_clean() { setRule("s5c", cancels: false, stale: false) }
    @Test func g_s5_stale() { setRule("s5s", cancels: false, stale: true) }
    @Test func g_s5_cancelled() { setRule("s5x", cancels: true, stale: true) }

    // s6: a rule in one graph of a shared pair, the deadline on the other.
    @Test func g_s6_shared() {
        scene { graph, _ in
            let shared = Graph(shared: graph)
            setDeadline(1, handle(shared))
            probe("s6.values", "own=\(deadline()) shared=\(deadline(handle(shared)))")
            let input = Attribute(value: 1)
            let a = rule("s6", "a") { step, _ in
                probe("s6.a", "passed=\(passed()) ifNeeded=\(cancelIfNeeded())")
                step.store(input.value)
            }
            let subgraph = Subgraph(graph: shared)
            let b = subgraph.apply {
                rule("s6", "b") { step, _ in
                    probe("s6.b", "passed=\(passed()) ifNeeded=\(cancelIfNeeded())")
                    step.store(input.value)
                }
            }
            read("s6", "a", a)
            read("s6", "b", b)
            withExtendedLifetime((shared, subgraph)) {}
        }
    }

    // s7: a rule without a value but with recorded inputs, one of which cancels.
    @Test func g_s7_valueGone() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let inner = canceller("s7", "inner", input)
            let second = canceller("s7", "second", input, cancels: { _ in false })
            let outer = rule("s7", "outer") { step, _ in step.store(inner.value + second.value) }
            read("s7", "outer", outer)
            input.value = 2
            outer.invalidateValue()
            state("s7", "outer", outer)
            read("s7", "outer", outer)
            state("s7", "second", second)
            read("s7", "outer", outer)
        }
    }

    // s8: a subgraph update over readers of a cancelled rule, and again after the input changed.
    @Test func g_s8_subgraph() {
        scene { _, subgraph in
            let input = Attribute(value: 1)
            let b = canceller("s8", "b", input)
            let x = rule("s8", "x") { step, _ in step.store(b.value) }
            let y = rule("s8", "y") { step, _ in step.store(x.value) }
            let c = canceller("s8", "c", input, cancels: { _ in false })
            let all = [("b", b), ("x", x), ("y", y), ("c", c)]
            for (_, attribute) in all {
                attribute.flags = AnyAttribute.Flags(rawValue: 1)
                _ = attribute.value
            }
            for value in 2 ... 3 {
                input.value = value
                probe("s8.update", value)
                subgraph.update(flags: AnyAttribute.Flags(rawValue: 1))
                for (label, attribute) in all { state("s8", label, attribute) }
                probe("s8.dirty", subgraph.isDirty(flags: AnyAttribute.Flags(rawValue: 1)))
            }
        }
    }

    // s9: a clean second reader of a rule that is cancelled without its input having been set.
    @Test func g_s9_otherReader() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = canceller("s9", "a", input, cancels: { $0 == 2 })
            let r = rule("s9", "r") { step, _ in step.store(a.value) }
            read("s9", "r", r)
            a.identifier.invalidateValue()
            read("s9", "a", a)
            state("s9", "r", r)
            read("s9", "r", r)
            read("s9", "a", a)
            read("s9", "r", r)
        }
    }
}
