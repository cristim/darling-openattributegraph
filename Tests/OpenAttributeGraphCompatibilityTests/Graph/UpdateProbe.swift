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
private func seededRule<R: Rule>(_ rule: __owned R, _ initialValue: __owned R.Value) -> Attribute<R.Value>

@_silgen_name("$s14AttributeGraph0A0V_12initialValueACyxGqd___xtc0D0Qyd__RszAA12StatefulRuleRd__lufC")
private func seededStatefulRule<R: StatefulRule>(_ rule: __owned R, _ initialValue: __owned R.Value) -> Attribute<R.Value>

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

    // q04-q06: what a mutated body shows.
    @Test func g_q04_mutateInvalidating() { mutate("q04", invalidating: true) }
    @Test func g_q05_mutateQuietly() { mutate("q05", invalidating: false) }
    @Test func g_q06_mutateNeverRun() { mutate("q06", invalidating: false, evaluated: false) }

    // q07-q09: AGGraphRegisterDependency.
    @Test func g_q07_registerAlways() { depend("q07", registers: { _ in true }) }
    @Test func g_q08_registerFirstRunOnly() { depend("q08", registers: { $0 == 1 }) }
    @Test func g_q09_registerOutside() {
        scene { _, _ in
            registerDependency(Attribute(value: 1).identifier)
            probe("q09", "outside returned")
        }
    }
    @Test func g_q09_registerSelf() {
        scene { _, _ in
            let a = rule("a") { a, _ in
                registerDependency(AnyAttribute.current!)
                a.store(1)
            }
            read("q09", "a", a)
        }
    }

    // q10: AGGraphWithoutUpdate.
    @Test func g_q10_withoutUpdate() {
        scene { _, _ in
            let input = Attribute(value: 1)
            let a = rule("a") { a, _ in
                var v = 0
                agWithoutUpdate {
                    probe("q10", "inside current=\(AnyAttribute.current?.rawValue ?? 0) subgraph=\(currentSubgraph() != nil)")
                    v = input.value
                }
                a.store(v)
            }
            read("q10", "a", a)
            input.value = 2
            state("q10", "a", a)
            read("q10", "a", a)
        }
    }

    // q11: the argument order of AGGraphWithMainThreadHandler, guessed as (graph, body, handler).
    @Test func g_q11_handler() {
        scene { graph, _ in
            let a = rule("a") { a, _ in a.store(1) }
            agWithMainThreadHandler(handle(graph), {
                probe("q11", "body entered")
                read("q11", "a", a)
            }, { work in
                probe("q11", "handler entered")
                work()
                probe("q11", "handler done")
            })
            probe("q11", "returned")
        }
    }

    // q12: AGRetainClosure and AGReleaseClosure.
    @Test func g_q12_closure() {
        alarm(20)
        weak var weakToken: Token?
        var storage: Closure
        do {
            let token = Token()
            weakToken = token
            storage = agRetainClosure { _ = token }
        }
        probe("q12", "after scope alive=\(weakToken != nil) thunk=\(storage.thunk != 0) context=\(storage.context != 0)")
        agReleaseClosure(storage)
        probe("q12", "after release alive=\(weakToken != nil)")
    }

    // q13: AGGraphInternAttributeType, guessed as (context, body type, make). The type is never run.
    @Test func g_q13_intern() {
        scene { graph, _ in
            typealias F = @convention(c) (Handle) -> Handle
            let context = symbol("AGGraphGetGraphContext", F.self)(handle(graph))
            let words = UnsafeMutablePointer<UInt>.allocate(capacity: 16)
            words.initialize(repeating: 0, count: 16)
            words[0] = unsafeBitCast(Body.self as Any.Type, to: UInt.self)
            words[1] = unsafeBitCast(Int.self as Any.Type, to: UInt.self)
            for round in 1 ... 2 {
                let index = agIntern(context, Body.self) {
                    probe("q13", "make called in round \(round)")
                    return UnsafeRawPointer(words)
                }
                probe("q13", "round \(round) index=\(index)")
            }
        }
    }

    // q14: visitBody.
    @Test func g_q14_visitRule() { visit("rule") { Attribute(SeedRule(seed: 6)).identifier } }
    @Test func g_q14_visitExternal() { visit("external") { Attribute(value: 6).identifier } }
    @Test func g_q14_visitOffset() {
        visit("offset") { Attribute(value: (1, 2)).unsafeOffset(at: 8, as: Int.self).identifier }
    }
    @Test func g_q14_visitIndirect() { visit("indirect") { IndirectAttribute(source: Attribute(value: 6)).identifier } }

    // q15-q17: creation and the current subgraph.
    @Test func g_q15_createWithoutSubgraph() {
        alarm(20)
        let graph = Graph()
        setCurrentSubgraph(nil)
        probe("q15", "current=\(currentSubgraph() != nil)")
        let a = Attribute(value: 1)
        probe("q15", "made value=\(a.value) subgraph=\(subgraphOf(a.identifier) != nil)")
        withExtendedLifetime(graph) {}
    }
    @Test func g_q16_indirectWithoutSubgraph() {
        scene { _, _ in
            let source = Attribute(value: 1)
            setCurrentSubgraph(nil)
            probe("q16", "making")
            let a = IndirectAttribute(source: source)
            probe("q16", "made value=\(a.wrappedValue) subgraph=\(subgraphOf(a.identifier) != nil)")
        }
    }
    @Test func g_q17_currentInRule() {
        alarm(20)
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        let a = subgraph.apply {
            rule("a") { a, _ in
                let current = currentSubgraph()
                probe("q17", "in rule current=\(current != nil) own=\(current == handle(subgraph))")
                let made = Attribute(value: 1)
                probe("q17", "made own=\(subgraphOf(made.identifier) == handle(subgraph))")
                a.store(1)
            }
        }
        probe("q17", "outside current=\(currentSubgraph() != nil)")
        read("q17", "a", a)
        withExtendedLifetime((graph, subgraph)) {}
    }

    // q18: the optional subgraph of attributes that are not ordinary ones.
    @Test func g_q18_subgraphOrNil() {
        scene { graph, subgraph in
            let pair = Attribute(value: (1, 2))
            let offset = pair.unsafeOffset(at: 8, as: Int.self)
            let indirect = IndirectAttribute(source: pair)
            for (label, a) in [("plain", pair.identifier), ("offset", offset.identifier), ("indirect", indirect.identifier)] {
                probe("q18", "\(label) own=\(subgraphOf(a) == handle(subgraph)) none=\(subgraphOf(a) == nil)")
            }
            let doomed = Subgraph(graph: graph)
            let gone = doomed.apply { Attribute(value: 1) }
            doomed.invalidate()
            probe("q18", "destroyed none=\(subgraphOf(gone.identifier) == nil)")
        }
    }

    // q19: weak attributes, live and dead.
    @Test func g_q19_weakNames() {
        scene { graph, _ in
            let doomed = Subgraph(graph: graph)
            let a = doomed.apply { Attribute(value: 1) }
            let weak = AnyWeakAttribute(a.identifier)
            probe("q19", "live description=\(weak) id=\(a.identifier)")
            probe("q19", "nil description=\(AnyWeakAttribute(nil))")
            doomed.invalidate()
            probe("q19", "dead description=\(weak)")
        }
    }

    // q20: _External, which exports no initializer and no requirement getter.
    @Test func g_q20_external() {
        alarm(20)
        guard let type = _typeByName("14AttributeGraph9_ExternalV") as? any _AttributeBody.Type else {
            probe("q20", "no type")
            return
        }
        probe("q20", "mode=\(type.comparisonMode) flags=\(type.flags)")
        probe("q20", "External<Int> mode=\(External<Int>.comparisonMode) flags=\(External<Int>.flags)")
        func describe<T: _AttributeBody>(_: T.Type) -> String { String(describing: unsafeBitCast((), to: T.self)) }
        probe("q20", "description=\(describe(type))")
        probe("q20", "External<Int> description=\(External<Int>())")
    }

    // q21-q35: setting a value while a rule runs. An abort is the answer.
    @Test func g_q21_setValue() { setting("q21") { probe("q21", "changed=\($0.setValue(20))") } }
    @Test func g_q22_valueAssign() { setting("q22") { $0.value = 20 } }
    @Test func g_q23_wrappedValue() {
        scene { _, _ in
            let target = Attribute(value: 10)
            let a = Attribute(Writer(target: target, source: Attribute(value: 1)))
            read("q23", "a", a)
            probe("q23", "target=\(target.value)")
        }
    }
    @Test func g_q24_setEqual() { setting("q24") { probe("q24", "changed=\($0.setValue(10))") } }
    @Test func g_q25_withoutUpdate() { setting("q25") { target in Graph.withoutUpdate { target.value = 20 } } }
    @Test func g_q26_updateCallback() {
        scene { graph, _ in
            let target = Attribute(value: 10)
            let a = rule("a") { a, _ in a.store(target.value) }
            read("q26", "a", a)
            graph.onUpdate {
                probe("q26", "setting from the update callback")
                target.value = 20
                probe("q26", "returned")
            }
            let b = rule("b") { b, _ in b.store(1) }
            read("q26", "b", b)
            read("q26", "a", a)
        }
    }
    @Test func g_q27_otherGraph() {
        alarm(20)
        let other = Graph()
        let elsewhere = Subgraph(graph: other)
        let far = elsewhere.apply { Attribute(value: 10) }
        setting("q27") { _ in far.value = 20 }
        withExtendedLifetime((other, elsewhere)) {}
    }
    @Test func g_q28_madeInTheRun() {
        setting("q28") { _ in
            let made = Attribute(value: 1)
            made.value = 20
            probe("q28", "made=\(made.value)")
        }
    }
    @Test func g_q29_noValueYet() {
        setting("q29") { _ in
            let made = Attribute<Int>(type: Int.self)
            probe("q29", "changed=\(made.setValue(20))")
        }
    }
    @Test func g_q30_indirect() {
        setting("q30") { target in
            let indirect = IndirectAttribute(source: target)
            indirect.wrappedValue = 20
        }
    }
    @Test func g_q31_part() {
        scene { _, _ in
            let pair = Attribute(value: (1, 2))
            let part = pair.unsafeOffset(at: 8, as: Int.self)
            let a = rule("a") { a, _ in
                probe("q31", "setting")
                part.value = 20
                probe("q31", "returned")
                a.store(1)
            }
            read("q31", "a", a)
        }
    }
    @Test func g_q32_contextClosure() {
        scene { _, _ in
            let target = Attribute(value: 10)
            let a = rule("a") { a, _ in a.store(1) }
            read("q32", "a", a)
            AnyRuleContext(attribute: a.identifier).update {
                probe("q32", "setting")
                target.value = 20
                probe("q32", "returned target=\(target.value)")
            }
        }
    }
    @Test func g_q33_mainThreadHandler() {
        scene { graph, _ in
            let target = Attribute(value: 10)
            let a = rule("a") { a, _ in
                probe("q33", "setting")
                target.value = 20
                probe("q33", "returned")
                a.store(1)
            }
            graph.withMainThreadHandler({ work in
                probe("q33", "handler")
                work()
            }, do: { read("q33", "a", a) })
        }
    }
    @Test func g_q34_otherThread() {
        setting("q34") { target in
            let done = DispatchSemaphore(value: 0)
            Thread {
                target.value = 20
                done.signal()
            }.start()
            if done.wait(timeout: .now() + 5) == .timedOut { probe("q34", "blocked for 5 s") }
        }
    }
    @Test func g_q35_invalidateInRule() { setting("q35") { $0.invalidateValue() } }
}
