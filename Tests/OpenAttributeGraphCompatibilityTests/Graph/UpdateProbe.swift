//
//  ModifyProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements of mutations, registrations and cancelled runs, never for a pull request: prints "PROBE wNN <value>",
//  asserts nothing. To run it, commit it as Graph/UpdateProbe.swift on a probe/* branch: probe.sh runs each g_ test in
//  its own process. A missing last line means an abort or the alarm: that is a result.
//  The C signatures are in no public header, so they are guesses that earlier probes ran with.
//  ComparisonPriority has no scene: low, default and high export property descriptors only, so their values are
//  compiled into clients and the runtime cannot tell them.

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

private func handle(_ object: AnyObject) -> Handle { Unmanaged.passUnretained(object).toOpaque() }

// MARK: - C entry points

@_silgen_name("AGGraphWithoutUpdate")
private func agWithoutUpdate(_ body: () -> Void)

// The graph that the cancel calls are given.
private var target: Handle!

private func cancel() {
    typealias F = @convention(c) (Handle) -> Void
    symbol("AGGraphCancelUpdate", F.self)(target)
}

private func wasCancelled() -> Bool {
    typealias F = @convention(c) (Handle) -> Bool
    return symbol("AGGraphUpdateWasCancelled", F.self)(target)
}

private func registerDependency(_ attribute: AnyAttribute) {
    typealias F = @convention(c) (UInt32) -> Void
    symbol("AGGraphRegisterDependency", F.self)(attribute.rawValue)
}

private func anyChanged() -> Bool {
    typealias F = @convention(c) (UnsafePointer<UInt32>, Int) -> Bool
    var none: UInt32 = 0
    return symbol("AGGraphAnyInputsChanged", F.self)(&none, 0)
}

private func current() -> String {
    AnyAttribute.current.map { "\($0.rawValue)" } ?? "nil"
}

// MARK: - Rules

private var runs: [String: Int] = [:]

/// A stateful rule whose body is a closure; `n` counts its runs from 1, `mark` is what a mutation changes.
private struct Step: StatefulRule {
    typealias Value = Int

    let question: String
    let label: String
    let body: (Step, Int) -> Void
    var mark = 1

    mutating func updateValue() {
        let n = (runs[label] ?? 0) + 1
        runs[label] = n
        probe(question, "\(label)#\(n) run mark=\(mark) had=\(old) modified=\(AnyAttribute.currentWasModified)")
        body(self, n)
        probe(question, "\(label)#\(n) end value=\(old)")
    }

    var old: String { hasValue ? "\(value)" : "none" }

    func store(_ new: Int) { value = new }
}

private func rule(_ question: String, _ label: String, _ body: @escaping (Step, Int) -> Void) -> Attribute<Int> {
    Attribute(Step(question: question, label: label, body: body))
}

private func state(_ question: String, _ label: String, _ attribute: Attribute<Int>) {
    probe(question, "\(label) state=\(attribute.valueState.rawValue) hasValue=\(attribute.hasValue) runs=\(runs[label] ?? 0)")
}

private func read(_ question: String, _ label: String, _ attribute: Attribute<Int>) {
    probe(question, "reading \(label)")
    let (value, changed) = attribute.changedValue()
    probe(question, "\(label) value=\(value) changed=\(changed) runs=\(runs[label] ?? 0)")
    state(question, label, attribute)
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

private let bit = AnyAttribute.Flags(rawValue: 1)

private func mutateSelf(_ question: String, invalidating: Bool) {
    let me = AnyAttribute.current!
    probe(question, "before mutate state=\(me.valueState.rawValue)")
    me.mutateBody(as: Step.self, invalidating: invalidating) { $0.mark += 1 }
    probe(question, "after mutate state=\(me.valueState.rawValue)")
}

// MARK: - Only an unread registered input

/// `u` reads nothing and registers `d` in every run. `d` has a value before `u` first runs if `dRanBefore`.
private func onlyRegistered(_ question: String, dRanBefore: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let d = rule(question, "d") { d, _ in d.store(input.value) }
        let u = rule(question, "u") { u, n in
            probe(question, "u#\(n) before register anyChanged=\(anyChanged()) d.runs=\(runs["d"] ?? 0)")
            registerDependency(d.identifier)
            probe(question, "u#\(n) after register anyChanged=\(anyChanged()) d.runs=\(runs["d"] ?? 0)")
            u.store(n)
        }
        if dRanBefore { read(question, "d", d) }
        read(question, "u", u)
        state(question, "d", d)
        input.value = 2
        state(question, "d", d)
        state(question, "u", u)
        read(question, "u", u)
        read(question, "u", u)
        state(question, "d", d)
        // A run that nothing registered caused.
        u.identifier.mutateBody(as: Step.self, invalidating: true) { $0.mark += 1 }
        read(question, "u", u)
    }
}

// MARK: - Mutation of a running rule

/// `a` mutates its own body in its second run, or in its first run if `first`.
private func selfMutation(_ question: String, invalidating: Bool, first: Bool = false) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = rule(question, "a") { a, n in
            let v = input.value
            if n == (first ? 1 : 2) { mutateSelf(question, invalidating: invalidating) }
            a.store(v)
        }
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
        read(question, "a", a)
        read(question, "a", a)
        input.value = 3
        read(question, "a", a)
    }
}

/// As above, but `a` mutates in every run up to its fifth, under Subgraph.update.
private func selfMutationInUpdate(_ question: String, invalidating: Bool) {
    scene { _, subgraph in
        let input = Attribute(value: 1)
        let a = rule(question, "a") { a, n in
            let v = input.value
            if n >= 2, n <= 5 { mutateSelf(question, invalidating: invalidating) }
            a.store(v)
        }
        a.flags = bit
        _ = a.value
        input.value = 2
        for pass in 1 ... 2 {
            probe(question, "update \(pass)")
            subgraph.update(flags: bit)
            state(question, "a", a)
            probe(question, "dirty=\(subgraph.isDirty(flags: bit))")
        }
        read(question, "a", a)
    }
}

/// The input `b` mutates its waiting reader `a` in the second run of `b`.
private func mutateReader(_ question: String, invalidating: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        var a: Attribute<Int>!
        let b = rule(question, "b") { b, n in
            b.store(input.value)
            if n == 2 {
                state(question, "a", a)
                a.identifier.mutateBody(as: Step.self, invalidating: invalidating) { $0.mark += 1 }
                state(question, "a", a)
            }
        }
        a = rule(question, "a") { a, _ in a.store(b.value) }
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
        read(question, "a", a)
        read(question, "a", a)
    }
}

// MARK: - Invalidating mutation before the first run

private func mutateBeforeFirstRun(_ question: String, reader: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = rule(question, "a") { a, _ in a.store(input.value) }
        let r = rule(question, "r") { r, _ in r.store(a.value) }
        state(question, "a", a)
        a.identifier.mutateBody(as: Step.self, invalidating: true) { $0.mark += 1 }
        state(question, "a", a)
        if reader { read(question, "r", r) }
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
    }
}

// MARK: - After a cancelled run

private enum Cancel { case beforeRegister, afterRegister }

/// `u` registers `d` in every run that is not cancelled first. Its second run, caused by `other`, cancels.
private func registrationAfterCancel(_ question: String, _ when: Cancel, store: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let other = Attribute(value: 1)
        let d = rule(question, "d") { d, _ in d.store(input.value) }
        let u = rule(question, "u") { u, n in
            let v = other.value
            if n == 2, when == .beforeRegister {
                cancel()
                if store { u.store(n) }
                return
            }
            registerDependency(d.identifier)
            if n == 2 { cancel() }
            probe(question, "u#\(n) other=\(v) anyChanged=\(anyChanged())")
            if n != 2 || store { u.store(n) }
        }
        read(question, "d", d)
        read(question, "u", u)
        other.value = 2
        read(question, "u", u)
        read(question, "u", u)
        read(question, "u", u)
        input.value = 2
        state(question, "u", u)
        read(question, "u", u)
        input.value = 3
        state(question, "u", u)
        read(question, "u", u)
    }
}

/// An invalidating mutation, then a run that cancels.
private func modifiedAfterCancel(_ question: String, store: Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = rule(question, "a") { a, n in
            let v = input.value
            if n == 2 { cancel() }
            if n != 2 || store { a.store(v) }
        }
        read(question, "a", a)
        a.identifier.mutateBody(as: Step.self, invalidating: true) { $0.mark += 1 }
        state(question, "a", a)
        read(question, "a", a)
        read(question, "a", a)
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
    }
}

// MARK: - Without update

private func cancelWithoutUpdate(_ question: String, _ hide: @escaping (() -> Void) -> Void) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = rule(question, "a") { a, n in
            let v = input.value
            if n == 2 {
                hide {
                    probe(question, "inside before wasCancelled=\(wasCancelled())")
                    cancel()
                    probe(question, "inside after wasCancelled=\(wasCancelled())")
                }
                probe(question, "outside wasCancelled=\(wasCancelled())")
            }
            a.store(10 * v)
        }
        read(question, "a", a)
        input.value = 2
        read(question, "a", a)
        read(question, "a", a)
        read(question, "a", a)
    }
}

/// `a` reads `hidden` only inside `hide`, and prints the current attribute there.
private func currentWithoutUpdate(_ question: String, _ hide: @escaping (() -> Void) -> Void) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let hidden = Attribute(value: 1)
        let a = rule(question, "a") { a, _ in
            let v = input.value
            probe(question, "before current=\(current())")
            hide {
                probe(question, "inside current=\(current()) hidden=\(hidden.value)")
            }
            probe(question, "after current=\(current())")
            a.store(v)
        }
        read(question, "a", a)
        hidden.value = 2
        state(question, "a", a)
        read(question, "a", a)
    }
}

private func throughC(_ body: () -> Void) { agWithoutUpdate(body) }

private func throughSwift(_ body: () -> Void) { Graph.withoutUpdate { body() } }

// MARK: - visitBody on a destroyed attribute

private struct SeedRule: Rule {
    let seed: Int
    var value: Int { seed }
}

private struct Visitor: AttributeBodyVisitor {
    let question: String

    mutating func visit<B: _AttributeBody>(body: UnsafePointer<B>) {
        probe(question, "visited \(B.self) stride=\(MemoryLayout<B>.stride)")
    }
}

private func visitDestroyed(_ question: String, _ make: () -> AnyAttribute) {
    scene { graph, _ in
        let child = Subgraph(graph: graph)
        let a = child.apply { make() }
        child.invalidate()
        probe(question, "destroyed, visiting")
        var visitor = Visitor(question: question)
        a.visitBody(&visitor)
        probe(question, "done")
    }
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    // w01-w02: anyInputsChanged when the only input is registered and never read.
    @Test func g_w01_onlyRegisteredRan() { onlyRegistered("w01", dRanBefore: true) }
    @Test func g_w02_onlyRegisteredNeverRan() { onlyRegistered("w02", dRanBefore: false) }

    // w03-w09: mutation of a running rule.
    @Test func g_w03_selfInvalidating() { selfMutation("w03", invalidating: true) }
    @Test func g_w04_selfQuiet() { selfMutation("w04", invalidating: false) }
    @Test func g_w05_selfFirstRun() { selfMutation("w05", invalidating: true, first: true) }
    @Test func g_w06_selfInvalidatingUpdate() { selfMutationInUpdate("w06", invalidating: true) }
    @Test func g_w07_selfQuietUpdate() { selfMutationInUpdate("w07", invalidating: false) }
    @Test func g_w08_readerInvalidating() { mutateReader("w08", invalidating: true) }
    @Test func g_w09_readerQuiet() { mutateReader("w09", invalidating: false) }

    // w10-w11: invalidating mutation before the first run.
    @Test func g_w10_mutateNeverRun() { mutateBeforeFirstRun("w10", reader: false) }
    @Test func g_w11_mutateNeverRunReader() { mutateBeforeFirstRun("w11", reader: true) }

    // w12-w17: registration and selfModified after a cancelled run.
    @Test func g_w12_cancelBeforeRegister() { registrationAfterCancel("w12", .beforeRegister, store: true) }
    @Test func g_w13_cancelBeforeRegisterNoStore() { registrationAfterCancel("w13", .beforeRegister, store: false) }
    @Test func g_w14_cancelAfterRegister() { registrationAfterCancel("w14", .afterRegister, store: true) }
    @Test func g_w15_cancelAfterRegisterNoStore() { registrationAfterCancel("w15", .afterRegister, store: false) }
    @Test func g_w16_modifiedCancelled() { modifiedAfterCancel("w16", store: true) }
    @Test func g_w17_modifiedCancelledNoStore() { modifiedAfterCancel("w17", store: false) }

    // w18-w21: cancel and the current attribute inside withoutUpdate, C then Swift.
    @Test func g_w18_cancelWithoutUpdateC() { cancelWithoutUpdate("w18", throughC) }
    @Test func g_w19_cancelWithoutUpdateSwift() { cancelWithoutUpdate("w19", throughSwift) }
    @Test func g_w20_currentWithoutUpdateC() { currentWithoutUpdate("w20", throughC) }
    @Test func g_w21_currentWithoutUpdateSwift() { currentWithoutUpdate("w21", throughSwift) }

    // w22-w23: visitBody on a destroyed attribute.
    @Test func g_w22_visitDestroyedRule() { visitDestroyed("w22") { Attribute(SeedRule(seed: 6)).identifier } }
    @Test func g_w23_visitDestroyedExternal() { visitDestroyed("w23") { Attribute(value: 6).identifier } }
}
