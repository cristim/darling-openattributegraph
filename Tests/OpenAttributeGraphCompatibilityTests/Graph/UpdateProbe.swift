//
//  EntryProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements for the remaining entry points, never for a pull request: prints "PROBE qNN <value>", asserts nothing.
//  To run it, commit it as Graph/UpdateProbe.swift on a probe/* branch: probe.sh runs each g_ test in its own process.
//  A missing last line means an abort or the alarm: that is a result.
//  The C signatures are in no public header, so they are guesses: a crash in q07 to q13 may only mean a wrong guess.
//  If the framework's interface lacks Attribute(_:initialValue:) (exported by Apple), delete the g_q01 to g_q03 tests.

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

@_silgen_name("AGGraphWithMainThreadHandler")
private func agWithMainThreadHandler(_ graph: Handle, _ body: () -> Void, _ handler: (() -> Void) -> Void)

private struct Closure {
    var thunk: UInt
    var context: UInt
}

@_silgen_name("AGRetainClosure")
private func agRetainClosure(_ body: @escaping () -> Void) -> Closure

@_silgen_name("AGReleaseClosure")
private func agReleaseClosure(_ closure: Closure)

@_silgen_name("AGGraphInternAttributeType")
private func agIntern(_ context: Handle, _ body: Any.Type, _ make: () -> UnsafeRawPointer) -> UInt32

private func registerDependency(_ attribute: AnyAttribute) {
    typealias F = @convention(c) (UInt32) -> Void
    symbol("AGGraphRegisterDependency", F.self)(attribute.rawValue)
}

private func stateBits(_ attribute: AnyAttribute) -> UInt32 { UInt32(attribute.valueState.rawValue) }

private func anyChanged() -> Bool {
    typealias F = @convention(c) (UnsafePointer<UInt32>, Int) -> Bool
    var none: UInt32 = 0
    return symbol("AGGraphAnyInputsChanged", F.self)(&none, 0)
}

private func currentSubgraph() -> Handle? {
    typealias F = @convention(c) () -> Handle?
    return symbol("AGSubgraphGetCurrent", F.self)()
}

private func setCurrentSubgraph(_ subgraph: Handle?) {
    typealias F = @convention(c) (Handle?) -> Void
    symbol("AGSubgraphSetCurrent", F.self)(subgraph)
}

private func subgraphOf(_ attribute: AnyAttribute) -> Handle? {
    typealias F = @convention(c) (UInt32) -> Handle?
    return symbol("AGGraphGetAttributeSubgraph2", F.self)(attribute.rawValue)
}

// MARK: - Rules

private var runs: [String: Int] = [:]

/// A stateful rule whose body is a closure; `n` counts its runs from 1.
private struct Step: StatefulRule {
    typealias Value = Int

    let label: String
    let body: (Step, Int) -> Void

    mutating func updateValue() {
        let n = (runs[label] ?? 0) + 1
        runs[label] = n
        body(self, n)
    }

    var old: String { hasValue ? "\(value)" : "none" }

    func store(_ new: Int) { value = new }
}

private func rule(_ label: String, _ body: @escaping (Step, Int) -> Void) -> Attribute<Int> {
    Attribute(Step(label: label, body: body))
}

// Attribute.init(_:initialValue:), exported but not in the interface the tests compile against.
@_silgen_name("$s14AttributeGraph0A0V_12initialValueACyxGqd___xtc0D0Qyd__RszAA4RuleRd__lufC")
private func seededRule<V, R: Rule>(_ rule: __owned R, _ initialValue: __owned V) -> Attribute<V> where R.Value == V

@_silgen_name("$s14AttributeGraph0A0V_12initialValueACyxGqd___xtc0D0Qyd__RszAA12StatefulRuleRd__lufC")
private func seededStatefulRule<V, R: StatefulRule>(_ rule: __owned R, _ initialValue: __owned V) -> Attribute<V> where R.Value == V

private struct Seeded: Rule {
    let source: Attribute<Int>

    var value: Int {
        probe("q01.run", "Rule input=\(source.value)")
        return source.value
    }
}

private func state(_ question: String, _ label: String, _ attribute: Attribute<Int>) {
    probe(question, "\(label) state=\(stateBits(attribute.identifier)) hasValue=\(attribute.hasValue) runs=\(runs[label] ?? 0)")
}

private func read(_ question: String, _ label: String, _ attribute: Attribute<Int>) {
    probe(question, "reading \(label)")
    let (value, changed) = attribute.changedValue()
    probe(question, "\(label) value=\(value) changed=\(changed) runs=\(runs[label] ?? 0)")
}

/// A graph and an applied subgraph, under an alarm.
private func scene(_ body: (Graph, Subgraph) -> Void) {
    alarm(20)
    let graph = Graph()
    let subgraph = Subgraph(graph: graph)
    subgraph.apply { body(graph, subgraph) }
    withExtendedLifetime((graph, subgraph)) {}
}

private func seeded(_ question: String, stores: Int?) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let step = Step(label: "a") { step, n in
            probe(question, "run#\(n) had=\(step.old) modified=\(AnyAttribute.currentWasModified) input=\(input.value)")
            if let stores { step.store(stores + input.value) }
        }
        let a = seededStatefulRule(step, 3)
        state(question, "a", a)
        let reader = rule("r") { r, n in
            let (value, changed) = a.changedValue()
            probe(question, "reader#\(n) \(value) changed=\(changed)")
            r.store(value)
        }
        read(question, "r", reader)
        state(question, "a", a)
        input.value = 2
        read(question, "r", reader)
        state(question, "a", a)
    }
}

private struct Marked: StatefulRule {
    typealias Value = Int

    let question: String
    var mark: Int
    let source: Attribute<Int>

    mutating func updateValue() {
        let me = AnyAttribute.current!
        probe(question, "run mark=\(mark) state=\(stateBits(me)) modified=\(AnyAttribute.currentWasModified) input=\(source.value)")
        value = mark
    }
}

private func mutate(_ question: String, invalidating: Bool, evaluated: Bool = true) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let a = Attribute(Marked(question: question, mark: 1, source: input))
        if evaluated { read(question, "a", a) }
        state(question, "a", a)
        a.mutateBody(as: Marked.self, invalidating: invalidating) { $0.mark += 1 }
        state(question, "a", a)
        read(question, "a", a)
        state(question, "a", a)
        input.value = 2
        read(question, "a", a)
        state(question, "a", a)
    }
}

/// `user` registers `dependency` in the runs that `registers` names.
private func depend(_ question: String, registers: @escaping (Int) -> Bool) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let other = Attribute(value: 1)
        let dependency = rule("d") { d, _ in d.store(input.value) }
        let user = rule("u") { u, n in
            let v = other.value
            if registers(n) {
                probe(question, "before register d.runs=\(runs["d"] ?? 0)")
                registerDependency(dependency.identifier)
                probe(question, "after register d.runs=\(runs["d"] ?? 0)")
            }
            probe(question, "u#\(n) other=\(v) anyChanged=\(anyChanged())")
            u.store(n)
        }
        read(question, "u", user)
        read(question, "u", user)
        input.value = 2
        state(question, "u", user)
        read(question, "u", user)
        other.value = 2
        read(question, "u", user)
        input.value = 3
        state(question, "u", user)
        read(question, "u", user)
    }
}

private final class Token {}

private struct Body: _AttributeBody {}

private struct SeedRule: Rule {
    let seed: Int
    var value: Int { seed }
}

private struct Visitor: AttributeBodyVisitor {
    mutating func visit<B: _AttributeBody>(body: UnsafePointer<B>) {
        probe("q14", "visited \(B.self) stride=\(MemoryLayout<B>.stride)")
        if B.self == SeedRule.self { probe("q14", "seed=\(UnsafeRawPointer(body).load(as: Int.self))") }
    }
}

private func visit(_ label: String, _ attribute: () -> AnyAttribute) {
    scene { _, _ in
        let a = attribute()
        var visitor = Visitor()
        probe("q14", "visiting \(label)")
        a.visitBody(&visitor)
        probe("q14", "done \(label)")
    }
}

/// `set` runs inside the second run of a rule; the value of `target` is printed afterwards.
private func setting(
    _ question: String,
    _ set: @escaping (Attribute<Int>) -> Void
) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let target = Attribute(value: 10)
        let a = rule("a") { a, n in
            let v = input.value
            if n == 2 {
                probe(question, "setting")
                set(target)
                probe(question, "returned")
            }
            a.store(v)
        }
        read(question, "a", a)
        probe(question, "target=\(target.value)")
        input.value = 2
        read(question, "a", a)
        probe(question, "target=\(target.value)")
        read(question, "a", a)
    }
}

private func setRead(
    _ question: String,
    reader: Bool = false,
    selfReads: Bool = false,
    staleReader: Bool = false,
    _ set: @escaping (Attribute<Int>) -> Void
) {
    scene { _, _ in
        let input = Attribute(value: 1)
        let other = Attribute(value: 0)
        let target = Attribute(value: 10)
        let r = rule("r") { r, _ in r.store(target.value + other.value) }
        let a = rule("a") { a, n in
            let v = input.value + (selfReads ? target.value : 0)
            if n == 2 {
                probe(question, "setting")
                set(target)
                probe(question, "returned")
            }
            a.store(v)
        }
        if reader { read(question, "r", r) }
        read(question, "a", a)
        input.value = 2
        if staleReader { other.value = 1 }
        read(question, "a", a)
        probe(question, "target=\(target.value)")
        if reader { read(question, "r", r) }
        read(question, "a", a)
    }
}

private struct Writer: StatefulRule {
    typealias Value = Int

    @Attribute var target: Int
    let source: Attribute<Int>

    mutating func updateValue() {
        let v = source.value
        probe("q23", "setting through the property wrapper")
        target = 20
        probe("q23", "returned")
        value = v
    }
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    // q01-q03: init(_:initialValue:).
    @Test func g_q01_seedStores() { seeded("q01", stores: 100) }
    @Test func g_q01_rule() {
        scene { _, _ in
            let a = seededRule(Seeded(source: Attribute(value: 1)), 3)
            state("q01", "a", a)
            read("q01", "a", a)
        }
    }
    @Test func g_q02_seedNeverStored() { seeded("q02", stores: nil) }
    @Test func g_q03_seedStoredAgain() { seeded("q03", stores: 2) }


    // v: sets of `target` in the second run of `a`, with `target` read by others.
    @Test func g_v1_cleanReader() { setRead("v1", reader: true) { $0.value = 20 } }
    @Test func g_v2_runningReader() { setRead("v2", selfReads: true) { $0.value = 20 } }
    @Test func g_v3_staleReader() { setRead("v3", reader: true, staleReader: true) { $0.value = 20 } }
    @Test func g_v4_equalValue() { setRead("v4", reader: true) { $0.value = 10 } }
    @Test func g_v5_invalidate() { setRead("v5", reader: true) { $0.invalidateValue() } }
    @Test func g_v6_otherThread() {
        setRead("v6", reader: true) { target in
            let done = DispatchSemaphore(value: 0)
            Thread { target.value = 20; done.signal() }.start()
            _ = done.wait(timeout: .now() + 5)
        }
    }
    @Test func g_v7_withoutUpdate() { setRead("v7", reader: true) { target in Graph.withoutUpdate { target.value = 20 } } }

    // v8: the setter runs as an input of a waiting rule, the target has no reader.
    @Test func g_v8_asInput() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let target = Attribute(value: 10)
            let b = rule("b") { b, n in
                b.store(input.value)
                if n == 2 {
                    probe("v8", "setting")
                    target.value = 20
                    probe("v8", "returned")
                }
            }
            let outer = rule("outer") { o, _ in o.store(b.value) }
            read("v8", "outer", outer)
            input.value = 2
            read("v8", "outer", outer)
            probe("v8", "target=\(target.value)")
        }
    }
}
