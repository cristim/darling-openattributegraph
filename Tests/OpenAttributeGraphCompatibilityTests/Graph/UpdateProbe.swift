//
//  TraceProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements for traces, never for a pull request: prints "PROBE tNN <value>", asserts nothing. To run it, commit it as
//  Graph/UpdateProbe.swift on a probe/* branch: probe.sh runs each g_ test in its own process. A missing last line
//  ("end") means an abort or the alarm: that is a result. A callback is known by its place in the struct that is handed
//  over (0 is the word before the first pointer), an argument by what it equals. The C signatures are guesses.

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

// MARK: - Recording

private var log: [String] = []
private var known: [UInt: String] = [0: "0"]
private var actions: [Int: () -> Void] = [:]
private var enabled: Int = 1
private let contextA = Handle.allocate(byteCount: 8, alignment: 8)
private let contextB = Handle.allocate(byteCount: 8, alignment: 8)
private let contextC = Handle.allocate(byteCount: 8, alignment: 8)

private func name(_ word: UInt) -> String {
    if let text = known[word] { return text }
    return word < 100_000 ? "\(word)" : "?"
}

private typealias Slot = @convention(c) (UInt, UInt, UInt, UInt, UInt, UInt, UInt) -> Int

private func called(_ slot: Int, _ words: [UInt]) -> Int {
    log.append("\(slot)(" + words.prefix(5).map(name).joined(separator: ",") + ")")
    if let action = actions.removeValue(forKey: slot) { action() }
    return enabled
}

private let slots: [Slot] = [
    { called(1, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(2, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(3, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(4, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(5, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(6, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(7, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(8, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(9, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(10, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(11, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(12, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(13, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(14, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(15, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(16, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(17, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(18, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(19, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(20, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(21, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(22, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(23, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(24, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(25, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(26, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(27, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(28, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(29, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(30, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(31, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(32, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(33, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(34, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(35, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(36, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(37, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(38, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(39, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(40, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(41, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(42, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(43, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(44, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(45, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(46, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(47, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(48, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(49, [$0, $1, $2, $3, $4, $5, $6]) },
    { called(50, [$0, $1, $2, $3, $4, $5, $6]) },
]

private func traceWords(_ first: UInt = 0) -> UnsafeMutablePointer<UInt> {
    let words = UnsafeMutablePointer<UInt>.allocate(capacity: slots.count + 1)
    words[0] = first
    for (index, slot) in slots.enumerated() { words[index + 1] = unsafeBitCast(slot, to: UInt.self) }
    return words
}

private func add(_ graph: Graph, _ trace: UnsafeMutablePointer<UInt>, _ context: Handle) -> UInt64 {
    typealias F = @convention(c) (Handle, UnsafeMutablePointer<UInt>, Handle) -> UInt64
    return symbol("AGGraphAddTrace", F.self)(handle(graph), trace, context)
}

private func remove(_ graph: Graph, _ id: UInt64) {
    typealias F = @convention(c) (Handle, UInt64) -> Void
    symbol("AGGraphRemoveTrace", F.self)(handle(graph), id)
}

private func set(_ graph: Graph, _ trace: UnsafeMutablePointer<UInt>?, _ context: Handle?) {
    typealias F = @convention(c) (Handle, UnsafeMutablePointer<UInt>?, Handle?) -> Void
    symbol("AGGraphSetTrace", F.self)(handle(graph), trace, context)
}

private func reset(_ graph: Graph) {
    typealias F = @convention(c) (Handle) -> Void
    symbol("AGGraphResetTrace", F.self)(handle(graph))
}

private func active(_ graph: Graph) -> Bool {
    typealias F = @convention(c) (Handle) -> Bool
    return symbol("AGGraphIsTracingActive", F.self)(handle(graph))
}

private let eventName = strdup("ProbeEvent")!

private func event(_ graph: Graph, _ value: UnsafeRawPointer) {
    typealias F = @convention(c) (Handle, UnsafePointer<CChar>, UnsafeRawPointer, UnsafeRawPointer) -> Void
    symbol("AGGraphAddTraceEvent", F.self)(handle(graph), eventName, value, unsafeBitCast(Int.self, to: UnsafeRawPointer.self))
}

private func named(_ graph: Graph, _ id: UInt32, _ arguments: UnsafeRawPointer?, _ count: UInt32) {
    typealias F = @convention(c) (Handle, UInt32, UInt32, UnsafeRawPointer?, UnsafeRawPointer?, UInt32) -> Void
    symbol("AGGraphAddNamedTraceEvent", F.self)(handle(graph), id, count, arguments, nil, 7)
}

private func show(_ question: String, _ label: String) {
    probe(question, "\(label): count=\(log.count) " + log.prefix(40).joined(separator: " "))
    log = []
}

private let number = UnsafeMutablePointer<Int>.allocate(capacity: 2)

private func scene(_ question: String, _ body: (Graph) -> Void) {
    alarm(30)
    freopen("/dev/null", "w", stderr)
    let graph = Graph()
    known[UInt(bitPattern: handle(graph))] = "graph"
    known[UInt(bitPattern: contextA)] = "A"
    known[UInt(bitPattern: contextB)] = "B"
    known[UInt(bitPattern: contextC)] = "C"
    known[UInt(bitPattern: eventName)] = "name"
    known[UInt(bitPattern: number)] = "value"
    known[UInt(bitPattern: unsafeBitCast(Int.self, to: UnsafeRawPointer.self))] = "Int"
    body(graph)
    withExtendedLifetime(graph) {}
    probe(question, "end")
}

private struct ProbeDouble: Rule {
    let input: Attribute<Int>
    var value: Int { input.value * 2 }
}

private struct ProbeSending: Rule {
    let graph: Graph
    var value: Int {
        event(graph, number)
        return 1
    }
}

@Suite(.serialized)
struct TraceProbe {
    // t01: which entry points exist.
    @Test func g_t01_symbols() {
        for name in ["AGGraphAddTrace", "AGGraphRemoveTrace", "AGGraphSetTrace", "AGGraphResetTrace", "AGGraphPrepareTrace",
                     "AGGraphSyncTracing", "AGGraphIsTracingActive", "AGGraphCopyTracePath", "AGGraphTraceEventEnabled",
                     "AGGraphAddTraceEvent", "AGGraphAddNamedTraceEvent", "AGGraphRegisterNamedTraceEvent",
                     "AGGraphGetTraceEventName", "AGGraphGetTraceEventSubsystem"] {
            probe("t01", "\(name) \(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) != nil)")
        }
        probe("t01", "end")
    }

    // t02: add, event, remove; and what an updated graph tells.
    @Test func g_t02_added() {
        scene("t02") { graph in
            let words = traceWords()
            probe("t02", "active \(active(graph))")
            let id = add(graph, words, contextA)
            show("t02", "add")
            probe("t02", "id zero=\(id == 0) active \(active(graph))")
            event(graph, number)
            show("t02", "event")
            let subgraph = Subgraph(graph: graph)
            show("t02", "subgraph")
            subgraph.apply {
                let input = Attribute(value: 1)
                let double = Attribute(ProbeDouble(input: input))
                show("t02", "attributes")
                _ = double.value
                show("t02", "update")
                input.value = 2
                show("t02", "set")
            }
            remove(graph, id)
            show("t02", "remove")
            event(graph, number)
            remove(graph, id)
            show("t02", "after")
            probe("t02", "active \(active(graph))")
            withExtendedLifetime(subgraph) {}
        }
    }

    // t03: is the struct copied? The words are changed after the call.
    @Test func g_t03_copied() {
        scene("t03") { graph in
            let words = traceWords()
            _ = add(graph, words, contextA)
            log = []
            for index in 1 ... slots.count { words[index] = 0 }
            event(graph, number)
            show("t03", "event after clearing the struct")
        }
    }

    // t04: does the first word choose the events?
    @Test func g_t04_firstWord() {
        scene("t04") { graph in
            for first: UInt in [0, 1, 2, 3, 4, 0xff] {
                let id = add(graph, traceWords(first), contextA)
                log = []
                event(graph, number)
                show("t04", "first=\(first) event")
                remove(graph, id)
                log = []
            }
        }
    }

    // t05: two added traces, a set one, replacing and resetting it.
    @Test func g_t05_set() {
        scene("t05") { graph in
            let words = traceWords()
            let id = add(graph, words, contextA)
            set(graph, words, contextB)
            show("t05", "add A, set B")
            event(graph, number)
            show("t05", "event")
            set(graph, words, contextC)
            show("t05", "set C")
            event(graph, number)
            show("t05", "event")
            reset(graph)
            show("t05", "reset")
            event(graph, number)
            show("t05", "event")
            remove(graph, id)
            show("t05", "remove A")
        }
    }

    @Test func g_t06_setNil() {
        scene("t06") { graph in
            set(graph, traceWords(), contextA)
            show("t06", "set")
            set(graph, nil, nil)
            show("t06", "set nil")
        }
    }

    // t07-t10: a callback that removes its trace, sends an event, reads an attribute, adds a trace.
    @Test func g_t07_removesItself() {
        scene("t07") { graph in
            var id: UInt64 = 0
            id = add(graph, traceWords(), contextA)
            _ = add(graph, traceWords(), contextB)
            log = []
            for slot in 1 ... slots.count { actions[slot] = { actions = [:]; remove(graph, id) } }
            event(graph, number)
            show("t07", "event whose first callback removes A")
            event(graph, number)
            show("t07", "event")
        }
    }

    @Test func g_t08_nestedEvent() {
        scene("t08") { graph in
            _ = add(graph, traceWords(), contextA)
            log = []
            for slot in 1 ... slots.count { actions[slot] = { actions = [:]; event(graph, number) } }
            event(graph, number)
            show("t08", "event inside a callback")
        }
    }

    @Test func g_t09_eventInARule() {
        scene("t09") { graph in
            let subgraph = Subgraph(graph: graph)
            subgraph.apply {
                let hidden = Attribute(value: 1)
                let sending = Attribute(ProbeSending(graph: graph))
                _ = add(graph, traceWords(), contextA)
                log = []
                _ = sending.value
                show("t09", "rule that sends")
                withExtendedLifetime(hidden) {}
            }
        }
    }

    // t10: two graphs; and two contexts of one shared graph.
    @Test func g_t10_otherGraph() {
        scene("t10") { graph in
            let other = Graph()
            let shared = Graph(shared: graph)
            known[UInt(bitPattern: handle(other))] = "other"
            known[UInt(bitPattern: handle(shared))] = "shared"
            _ = add(graph, traceWords(), contextA)
            log = []
            event(other, number)
            show("t10", "event of another graph")
            event(shared, number)
            show("t10", "event of the shared one")
            probe("t10", "active other=\(active(other)) shared=\(active(shared))")
            shared.invalidate()
            show("t10", "shared one invalidated")
        }
    }

    // t11-t12: the graph goes away.
    @Test func g_t11_invalidated() {
        scene("t11") { graph in
            _ = add(graph, traceWords(), contextA)
            set(graph, traceWords(), contextB)
            log = []
            graph.invalidate()
            show("t11", "invalidate")
        }
    }

    @Test func g_t12_released() {
        scene("t12") { _ in
            var other: Graph? = Graph()
            known[UInt(bitPattern: handle(other!))] = "other"
            _ = add(other!, traceWords(), contextA)
            log = []
            other = nil
            show("t12", "release")
        }
    }

    // t13-t15: named events.
    @Test func g_t13_register() {
        scene("t13") { _ in
            typealias R = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>?) -> UInt32
            typealias G = @convention(c) (UInt32) -> UnsafePointer<CChar>?
            let register = symbol("AGGraphRegisterNamedTraceEvent", R.self)
            let first = register("ProbeOne", "ProbeSystem")
            probe("t13", "first small=\(first < 1000) zero=\(first == 0)")
            probe("t13", "second minus first \(Int64(register("ProbeTwo", "ProbeSystem")) - Int64(first))")
            probe("t13", "same again \(register("ProbeOne", "ProbeSystem") == first)")
            probe("t13", "other subsystem same \(register("ProbeOne", "ProbeOther") == first)")
            let none = register("ProbeThree", nil)
            probe("t13", "no subsystem same \(none == first)")
            for (label, id) in [("first", first), ("none", none)] {
                let text = symbol("AGGraphGetTraceEventName", G.self)(id).map { String(cString: $0) }
                let system = symbol("AGGraphGetTraceEventSubsystem", G.self)(id).map { String(cString: $0) }
                probe("t13", "\(label) name \(text.map { $0.hasPrefix("Probe") ? $0 : "?" } ?? "nil")")
                probe("t13", "\(label) subsystem \(system.map { $0.hasPrefix("Probe") || $0.isEmpty ? "'\($0)'" : "?" } ?? "nil")")
            }
        }
    }

    @Test func g_t14_unknownName() {
        scene("t14") { _ in
            typealias G = @convention(c) (UInt32) -> UnsafePointer<CChar>?
            probe("t14", "zero nil=\(symbol("AGGraphGetTraceEventName", G.self)(0) == nil)")
            probe("t14", "large nil=\(symbol("AGGraphGetTraceEventName", G.self)(90_000) == nil)")
        }
    }

    @Test func g_t15_named() {
        scene("t15") { graph in
            typealias R = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>?) -> UInt32
            typealias E = @convention(c) (UInt32) -> Bool
            let id = symbol("AGGraphRegisterNamedTraceEvent", R.self)("ProbeOne", "ProbeSystem")
            let isEnabled = symbol("AGGraphTraceEventEnabled", E.self)
            known[UInt(id)] = "id"
            probe("t15", "enabled \(isEnabled(id))")
            named(graph, id, number, 2)
            for answer in [1, 0] {
                enabled = answer
                let trace = add(graph, traceWords(), contextA)
                log = []
                probe("t15", "answer \(answer) enabled \(isEnabled(id))")
                show("t15", "asked")
                named(graph, id, number, 2)
                show("t15", "event")
                remove(graph, trace)
                log = []
            }
            enabled = 1
        }
    }

    // t16: what preparing and synchronizing tell, and the path.
    @Test func g_t16_prepare() {
        scene("t16") { graph in
            let subgraph = Subgraph(graph: graph)
            subgraph.apply {
                let input = Attribute(value: 1)
                _ = Attribute(ProbeDouble(input: input)).value
            }
            _ = add(graph, traceWords(), contextA)
            log = []
            typealias F = @convention(c) (Handle) -> Void
            symbol("AGGraphSyncTracing", F.self)(handle(graph))
            show("t16", "sync")
            symbol("AGGraphPrepareTrace", F.self)(handle(graph))
            show("t16", "prepare")
            typealias P = @convention(c) (Handle?) -> UnsafeRawPointer?
            probe("t16", "path nil=\(symbol("AGGraphCopyTracePath", P.self)(nil) == nil)")
            withExtendedLifetime(subgraph) {}
        }
    }
}
