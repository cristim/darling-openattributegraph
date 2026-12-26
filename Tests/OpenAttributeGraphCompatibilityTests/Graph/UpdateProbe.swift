//
//  TreeElementProbe.swift
//  OpenAttributeGraphCompatibilityTests
//
//  Measurements of tree elements only, never for a pull request: prints "PROBE <question> <value>", asserts nothing.
//  To run it, commit it as Graph/UpdateProbe.swift on a probe/* branch: probe.sh runs each g_ test in its own process.
//  Calls exported functions only. Their signatures beyond the public header are guesses, so read a crash as
//  "the guess or the case is wrong", and check the q00 lines first.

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

private func raw(_ type: Any.Type) -> UnsafeRawPointer { unsafeBitCast(type, to: UnsafeRawPointer.self) }
private func pointer(_ object: AnyObject) -> Handle { Unmanaged.passUnretained(object).toOpaque() }

private var names: [UInt32: String] = [:]

private func name(_ raw: UInt32) -> String { names[raw] ?? "raw\(raw)" }

@discardableResult
private func named<V>(_ attribute: Attribute<V>, _ label: String) -> Attribute<V> {
    names[attribute.identifier.rawValue] = label
    return attribute
}

private func make(_ label: String, _ value: Int = 0) -> Attribute<Int> { named(Attribute(value: value), label) }

// MARK: - Recording

private func begin(_ value: Attribute<Int>, _ flags: UInt32 = 0) {
    typealias F = @convention(c) (UInt32, UnsafeRawPointer, UInt32) -> Void
    symbol("AGSubgraphBeginTreeElement", F.self)(value.identifier.rawValue, raw(Int.self), flags)
}

private func addRaw(_ value: Attribute<Int>, _ key: UnsafePointer<CChar>?, _ flags: UInt32 = 0) {
    typealias F = @convention(c) (UInt32, UnsafeRawPointer, UnsafePointer<CChar>?, UInt32) -> Void
    symbol("AGSubgraphAddTreeValue", F.self)(value.identifier.rawValue, raw(Int.self), key, flags)
}

private func add(_ value: Attribute<Int>, _ key: String, _ flags: UInt32 = 0) {
    key.withCString { addRaw(value, $0, flags) }
}

private func end(_ value: Attribute<Int>) {
    typealias F = @convention(c) (UInt32) -> Void
    symbol("AGSubgraphEndTreeElement", F.self)(value.identifier.rawValue)
}

private func element(_ value: Attribute<Int>, _ flags: UInt32 = 0, _ body: () -> Void = {}) {
    begin(value, flags)
    body()
    end(value)
}

private func setOwner(_ subgraph: Subgraph, _ owner: Attribute<Int>) {
    typealias F = @convention(c) (Handle, UInt32) -> Void
    symbol("AGSubgraphSetTreeOwner", F.self)(pointer(subgraph), owner.identifier.rawValue)
}

// MARK: - Reading

private func root(_ subgraph: Subgraph) -> Handle? {
    typealias F = @convention(c) (Handle) -> Handle?
    return symbol("AGSubgraphGetTreeRoot", F.self)(pointer(subgraph))
}

private func word(_ function: String, _ handle: Handle) -> UInt32 {
    typealias F = @convention(c) (Handle) -> UInt32
    return symbol(function, F.self)(handle)
}

private func link(_ function: String, _ handle: Handle) -> Handle? {
    typealias F = @convention(c) (Handle) -> Handle?
    return symbol(function, F.self)(handle)
}

private func parent(_ handle: Handle) -> Handle? { link("AGTreeElementGetParent", handle) }
private func valueName(_ handle: Handle) -> String { name(word("AGTreeElementGetValue", handle)) }
private func describe(_ handle: Handle?) -> String { handle.map(valueName) ?? "nil" }

// The size of an iterator is not declared anywhere public. A struct of more than 16 bytes is returned through a hidden
// first pointer on x86_64, a smaller one in two registers: call the first way, and if nothing was written, the second.
private func iterator(_ function: String, _ handle: Handle) -> (Handle, String) {
    let size = 128
    let buffer = Handle.allocate(byteCount: size, alignment: 16)
    buffer.initializeMemory(as: UInt8.self, repeating: 0, count: size)
    #if arch(x86_64)
    typealias Indirect = @convention(c) (Handle, Handle) -> Void
    symbol(function, Indirect.self)(buffer, handle)
    let written = (0 ..< size).last { buffer.load(fromByteOffset: $0, as: UInt8.self) != 0 }
    if let written { return (buffer, "indirect, last nonzero byte \(written)") }
    typealias Registers = @convention(c) (Handle) -> lldiv_t
    let pair = symbol(function, Registers.self)(handle)
    buffer.storeBytes(of: pair, as: lldiv_t.self)
    return (buffer, "registers")
    #else
    fatalError("x86_64 only")
    #endif
}

private func handles(_ make: String, _ next: String, _ handle: Handle) -> [Handle] {
    let (state, _) = iterator(make, handle)
    var result: [Handle] = []
    typealias F = @convention(c) (Handle) -> Handle?
    while result.count < 16, let item = symbol(next, F.self)(state) {
        result.append(item)
    }
    return result
}

private func children(_ handle: Handle) -> [Handle] {
    handles("AGTreeElementMakeChildIterator", "AGTreeElementGetNextChild", handle)
}

private func localChildren(_ handle: Handle) -> [Handle] {
    handles("AGTreeElementMakeChildIterator", "AGTreeElementGetNextChild2", handle)
}

private func values(_ handle: Handle) -> [Handle] {
    handles("AGTreeElementMakeValueIterator", "AGTreeElementGetNextValue", handle)
}

// The nodes, and the word that ended the list (0 and AGAttributeNil = 2 are taken as ends).
private func nodes(_ handle: Handle) -> (list: [String], end: String) {
    let (state, _) = iterator("AGTreeElementMakeNodeIterator", handle)
    var result: [String] = []
    typealias F = @convention(c) (Handle) -> UInt32
    while result.count < 16 {
        let node = symbol("AGTreeElementGetNextNode", F.self)(state)
        if node == 0 || node == 2 { return (result, "\(node)") }
        result.append(name(node))
    }
    return (result, "none")
}

private func key(_ value: Handle) -> UnsafePointer<CChar>? {
    typealias F = @convention(c) (Handle) -> UnsafePointer<CChar>?
    return symbol("AGTreeValueGetKey", F.self)(value)
}

private func describeValue(_ value: Handle) -> String {
    let text = key(value).map { String(cString: $0) } ?? "NULL"
    return "\(text):\(name(word("AGTreeValueGetValue", value))):\(word("AGTreeValueGetFlags", value))"
}

private func dump(_ handle: Handle?, _ depth: Int = 0) -> String {
    guard let handle else { return "nil" }
    if depth > 3 { return "..." }
    let below = children(handle).map { dump($0, depth + 1) }.joined(separator: " ")
    return "\(valueName(handle))(f=\(word("AGTreeElementGetFlags", handle)) n=[\(nodes(handle).list.joined(separator: ","))]"
        + " v=[\(values(handle).map(describeValue).joined(separator: ","))] c=[\(below)])"
}

// MARK: - Scenes

private func scene(record: Bool = true) -> (Graph, Subgraph) {
    alarm(20)
    if record { Subgraph.setShouldRecordTree() }
    let graph = Graph()
    return (graph, Subgraph(graph: graph))
}

// A parent with one element "a" that holds the node "n", and an attribute "lone" in no element.
private func family() -> (Graph, Subgraph, Subgraph, a: Attribute<Int>, n: Attribute<Int>, lone: Attribute<Int>) {
    let (graph, top) = scene()
    var made: (Attribute<Int>, Attribute<Int>, Attribute<Int>)!
    top.apply {
        let lone = make("lone"), a = make("a")
        var n: Attribute<Int>!
        element(a) { n = make("n") }
        made = (a, n, lone)
    }
    return (graph, top, Subgraph(graph: graph), made.0, made.1, made.2)
}

@discardableResult
private func record(in subgraph: Subgraph, _ label: String) -> Attribute<Int> {
    subgraph.apply {
        let value = make(label)
        element(value) { _ = make("\(label)node") }
        return value
    }
}

private func report(_ question: String, _ top: Subgraph, _ child: Subgraph) {
    let above = root(top), below = root(child)
    probe(question, "top=\(dump(above)) child=\(dump(below)) childParent=\(describe(below.flatMap(parent)))"
        + " topLocal=\(above.map { localChildren($0).map(valueName) } ?? [])")
}

private func onThread(_ body: @escaping () -> Void) {
    let done = DispatchSemaphore(value: 0)
    Thread { body(); done.signal() }.start()
    done.wait()
}

private func environment(_ question: String, _ text: String?) {
    alarm(20)
    if let text { setenv("AG_TREE", text, 1) } else { unsetenv("AG_TREE") }
    probe(question, "shouldRecordTree=\(Subgraph.shouldRecordTree)")
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    // q00: are the guesses about the calls right.
    @Test func g_q00_iteratorShapes() {
        let (graph, s) = scene()
        record(in: s, "a")
        guard let r = root(s) else { return probe("q00.root", "nil") }
        for kind in ["Child", "Node", "Value"] {
            probe("q00.shape\(kind)", iterator("AGTreeElementMake\(kind)Iterator", r).1)
        }
        let list = nodes(r)
        probe("q00.nodes", "\(list.list) end=\(list.end)")
        withExtendedLifetime((graph, s)) {}
    }

    // q01: the switch.
    @Test func g_q01_unset() { environment("q01.unset", nil) }
    @Test func g_q01_one() { environment("q01.env1", "1") }
    @Test func g_q01_zero() { environment("q01.env0", "0") }

    // q02: calls while recording is off.
    @Test func g_q02_off() {
        setenv("AG_TREE", "0", 1)
        let (graph, s) = scene(record: false)
        s.apply { element(make("c")) { add(make("v"), "k") } }
        s.apply {
            let value = make("swift")
            Subgraph.beginTreeElement(value: value, flags: 0)
            Subgraph.endTreeElement(value: value)
        }
        Subgraph.setShouldRecordTree()
        probe("q02.off", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q03: no current subgraph.
    @Test func g_q03_begin() {
        let (graph, s) = scene()
        let a = s.apply { make("a") }
        probe("q03.begin", "calling")
        begin(a)
        probe("q03.begin", "returned root=\(describe(root(s)))")
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q03_add() {
        let (graph, s) = scene()
        let a = s.apply { make("a") }
        probe("q03.add", "calling")
        add(a, "k")
        probe("q03.add", "returned root=\(describe(root(s)))")
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q03_end() {
        let (graph, s) = scene()
        let a = s.apply { make("a") }
        probe("q03.end", "calling")
        end(a)
        probe("q03.end", "returned")
        withExtendedLifetime((graph, s)) {}
    }

    // q04: unbalanced begin and end.
    @Test func g_q04_endOnly() {
        let (graph, s) = scene()
        probe("q04.endOnly", "calling")
        s.apply { end(make("a")) }
        probe("q04.endOnly", "returned root=\(describe(root(s)))")
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q04_stillOpen() {
        let (graph, s) = scene()
        s.apply { begin(make("a")) }
        probe("q04.openAtRead", dump(root(s)))
        s.apply { _ = make("later") }
        probe("q04.nodeAfterLeavingApply", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q04_mismatch() {
        let (graph, s) = scene()
        s.apply {
            let a = make("a"), b = make("b")
            begin(a)
            end(b)
            _ = make("after")
        }
        probe("q04.endOtherValue", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q04_outerFirst() {
        let (graph, s) = scene()
        s.apply {
            let a = make("a"), b = make("b")
            begin(a)
            begin(b)
            end(a)
            _ = make("after")
            add(a, "after")
        }
        probe("q04.endOuterWithInnerOpen", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q05: does the open element belong to the thread or to the subgraph.
    @Test func g_q05_node() {
        let (graph, s) = scene()
        let other = Subgraph(graph: graph)
        s.apply { element(make("a")) { other.apply { _ = make("foreign") } } }
        probe("q05.otherSubgraphNode", "s=\(dump(root(s))) other=\(dump(root(other)))")
        withExtendedLifetime((graph, s, other)) {}
    }

    @Test func g_q05_element() {
        let (graph, s) = scene()
        let other = Subgraph(graph: graph)
        s.apply { element(make("a")) { record(in: other, "b"); _ = make("after") } }
        report("q05.otherSubgraphElement", s, other)
        withExtendedLifetime((graph, s, other)) {}
    }

    @Test func g_q05_value() {
        let (graph, s) = scene()
        let other = Subgraph(graph: graph)
        s.apply { element(make("a")) { other.apply { add(make("v"), "k") } } }
        probe("q05.otherSubgraphValue", "s=\(dump(root(s))) other=\(dump(root(other)))")
        withExtendedLifetime((graph, s, other)) {}
    }

    // q06: threads.
    @Test func g_q06_threads() {
        let (graph, s) = scene()
        let a = s.apply { make("a") }
        s.apply { begin(a) }
        onThread {
            s.apply {
                _ = make("threadNode")
                add(a, "thread")
                element(make("threadChild"))
            }
        }
        s.apply { end(a) }
        probe("q06.threads", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q07: what an element gives back.
    @Test func g_q07_readback() {
        let (graph, s) = scene()
        s.apply {
            let a = make("a"), b = make("b")
            element(a, 0xffff_fff1) { add(b, "k", 0xffff_fff2); element(b, 1) }
        }
        guard let r = root(s) else { return probe("q07.readback", "no root") }
        let type = link("AGTreeElementGetType", r).map { UnsafeRawPointer($0) == raw(Int.self) }
        let valueType = values(r).first.flatMap { link("AGTreeValueGetType", $0) }.map { UnsafeRawPointer($0) == raw(Int.self) }
        probe("q07.readback", "\(dump(r)) typeIsInt=\(type.map(String.init) ?? "nil") valueTypeIsInt=\(valueType.map(String.init) ?? "nil")"
            + " rootParent=\(describe(parent(r))) childParent=\(describe(children(r).first.flatMap(parent)))"
            + " sameHandleAgain=\(root(s) == r)")
        withExtendedLifetime((graph, s)) {}
    }

    // q08: several elements at the top.
    @Test func g_q08_twoTops() {
        let (graph, s) = scene()
        s.apply { element(make("first")); element(make("second")) }
        let r = root(s)
        probe("q08.twoTops", "root=\(dump(r)) rootParent=\(describe(r.flatMap(parent)))")
        s.apply { element(make("first")) }
        probe("q08.sameValueAgain", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q09: orders.
    @Test func g_q09_order() {
        let (graph, s) = scene()
        s.apply {
            element(make("top")) {
                element(make("c1")); _ = make("n1"); add(make("v1"), "k1")
                element(make("c2")); _ = make("n2"); add(make("v2"), "k2")
                element(make("c3")); _ = make("n3"); add(make("v3"), "k3")
            }
        }
        probe("q09.order", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q10: which attributes are nodes.
    @Test func g_q10_kinds() {
        let (graph, s) = scene()
        s.apply {
            let source = make("before"), a = make("a")
            element(a) {
                _ = make("plain")
                named(IndirectAttribute(source: source).projectedValue, "indirectProjected")
                named(source.unsafeOffset(at: 0, as: Int.self), "offset")
                let pair = IndirectAttribute(source: source)
                names[pair.identifier.rawValue] = "indirect"
            }
        }
        probe("q10.kinds", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q10_ruleRunInside() {
        let (graph, s) = scene()
        s.apply {
            let rule = named(Attribute(Making()), "rule")
            element(make("a")) { _ = rule.value }
        }
        probe("q10.ruleRunInside", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q11: keys.
    @Test func g_q11_copied() {
        let (graph, s) = scene()
        let text = strdup("key")!
        s.apply {
            let a = make("a")
            element(a) { addRaw(a, text); add(a, "dup"); add(a, "dup", 1); add(a, "") }
        }
        text.pointee = CChar(UInt8(ascii: "X"))
        guard let r = root(s), let first = values(r).first else { return probe("q11.copied", "no value") }
        probe("q11.copied", "\(values(r).map(describeValue)) samePointer=\(key(first) == UnsafePointer(text))")
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q11_nilKey() {
        let (graph, s) = scene()
        probe("q11.nilKey", "calling")
        s.apply { let a = make("a"); element(a) { addRaw(a, nil) } }
        probe("q11.nilKey", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q12: a value outside any element.
    @Test func g_q12_outside() {
        let (graph, s) = scene()
        s.apply { add(make("v"), "early") }
        probe("q12.beforeAnyElement", dump(root(s)))
        s.apply { element(make("a")); add(make("w"), "late") }
        probe("q12.afterElement", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // q13 to q15: child subgraphs and owners.
    @Test func g_q13_childOnly() {
        let (graph, top, child, _, _, _) = family()
        top.addChild(child)
        record(in: child, "c")
        report("q13.addChildNoOwner", top, child)
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_q14_ownerBefore() {
        let (graph, top, child, a, _, _) = family()
        top.addChild(child)
        setOwner(child, a)
        record(in: child, "c")
        report("q14.ownerValueBefore", top, child)
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_q14_ownerAfter() {
        let (graph, top, child, a, _, _) = family()
        record(in: child, "c")
        setOwner(child, a)
        report("q14.ownerValueAfterNoAddChild", top, child)
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_q14_ownerNode() {
        let (graph, top, child, _, n, _) = family()
        setOwner(child, n)
        record(in: child, "c")
        report("q14.ownerIsNode", top, child)
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_q14_ownerLone() {
        let (graph, top, child, _, _, lone) = family()
        top.addChild(child)
        setOwner(child, lone)
        record(in: child, "c")
        report("q14.ownerInNoElement", top, child)
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_q14_createWithAttribute() {
        let (graph, top, _, a, _, _) = family()
        typealias F = @convention(c) (Handle, UInt32) -> Handle
        let made = symbol("AGSubgraphCreate2", F.self)(pointer(graph), a.identifier.rawValue)
        let child = Unmanaged<Subgraph>.fromOpaque(made).takeRetainedValue()
        record(in: child, "c")
        report("q14.createdWithAttribute", top, child)
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_q14_ownerIsOwnElement() {
        let (graph, s) = scene()
        let c = record(in: s, "c")
        probe("q14.ownerOwnElement", "calling")
        setOwner(s, c)
        probe("q14.ownerOwnElement", "root=\(describe(root(s))) rootParent=\(describe(root(s).flatMap(parent)))")
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q14_ownerWhileOff() {
        setenv("AG_TREE", "0", 1)
        alarm(20)
        let graph = Graph()
        let top = Subgraph(graph: graph), child = Subgraph(graph: graph)
        let a = top.apply { make("a") }
        setOwner(child, a)
        Subgraph.setShouldRecordTree()
        top.apply { element(a) }
        record(in: child, "c")
        report("q14.ownerSetWhileOff", top, child)
        withExtendedLifetime((graph, top, child)) {}
    }

    // q16: invalidation.
    @Test func g_q16_parentAfter() {
        let (graph, top, child, a, _, _) = family()
        top.addChild(child)
        setOwner(child, a)
        record(in: child, "c")
        probe("q16.parentBefore", dump(root(top)))
        child.invalidate()
        probe("q16.parentAfterChildInvalidated", dump(root(top)))
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_q16_rootOfInvalidated() {
        let (graph, s) = scene()
        record(in: s, "a")
        s.invalidate()
        probe("q16.rootOfInvalidated", "calling")
        probe("q16.rootOfInvalidated", describe(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q16_heldHandle() {
        let (graph, s) = scene()
        record(in: s, "a")
        guard let r = root(s) else { return probe("q16.heldHandle", "no root") }
        s.invalidate()
        probe("q16.heldHandle", "calling")
        probe("q16.heldHandle", dump(r))
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q16_deferred() {
        let (graph, s) = scene()
        record(in: s, "a")
        let was = graph.beginDeferringSubgraphInvalidation()
        s.invalidate()
        probe("q16.deferred", "calling")
        let r = root(s)
        probe("q16.deferred", dump(r))
        graph.endDeferringSubgraphInvalidation(wasDeferring: was)
        probe("q16.afterDeferral", describe(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_q16_recordIntoInvalidated() {
        let (graph, s) = scene()
        let other = Subgraph(graph: graph)
        let a = other.apply { make("a") }
        s.invalidate()
        probe("q16.recordIntoInvalidated", "calling")
        s.apply { element(a) }
        probe("q16.recordIntoInvalidated", describe(root(s)))
        withExtendedLifetime((graph, s, other)) {}
    }

    // q17: an attribute of an element is destroyed while the element stays.
    @Test func g_q17_destroyed() {
        let (graph, s) = scene()
        let other = Subgraph(graph: graph)
        let gone = other.apply { make("gone") }
        s.apply {
            let a = make("a")
            element(a) {
                element(gone) { element(make("grandchild")) }
                add(gone, "gone")
                add(a, "kept")
            }
        }
        probe("q17.before", dump(root(s)))
        other.invalidate()
        probe("q17.after", "calling")
        probe("q17.after", dump(root(s)))
        withExtendedLifetime((graph, s, other)) {}
    }

    @Test func g_q17_destroyedNode() {
        let (graph, s) = scene()
        let other = Subgraph(graph: graph)
        s.apply { element(make("a")) { other.apply { _ = make("gone") } } }
        probe("q17.nodeBefore", dump(root(s)))
        other.invalidate()
        probe("q17.nodeAfter", dump(root(s)))
        withExtendedLifetime((graph, s, other)) {}
    }

    // q18: across graphs.
    @Test func g_q18_twoGraphs() {
        let (graph, s) = scene()
        let second = Graph()
        let other = Subgraph(graph: second)
        let foreign = other.apply { make("foreign") }
        s.apply {
            element(make("a")) {
                add(foreign, "foreign")
                record(in: other, "b")
            }
        }
        report("q18.twoGraphs", s, other)
        withExtendedLifetime((graph, s, second, other)) {}
    }

    @Test func g_q18_ownerAcrossGraphs() {
        let (graph, top, _, a, _, _) = family()
        let second = Graph()
        let child = Subgraph(graph: second)
        probe("q18.ownerAcrossGraphs", "calling")
        setOwner(child, a)
        record(in: child, "c")
        report("q18.ownerAcrossGraphs", top, child)
        withExtendedLifetime((graph, top, second, child)) {}
    }

    // q19: an iterator while the element grows.
    @Test func g_q19_mutation() {
        let (graph, s) = scene()
        let a = s.apply { make("a") }
        s.apply { begin(a); element(make("c1")) }
        guard let r = root(s) else { return probe("q19.mutation", "no root while open") }
        let (state, _) = iterator("AGTreeElementMakeChildIterator", r)
        typealias F = @convention(c) (Handle) -> Handle?
        let next = symbol("AGTreeElementGetNextChild", F.self)
        let first = describe(next(state))
        s.apply { element(make("c2")); end(a) }
        probe("q19.mutation", "first=\(first) then=\(describe(next(state))),\(describe(next(state))) atEndAgain=\(describe(next(state)))")
        withExtendedLifetime((graph, s)) {}
    }
}

private struct Making: Rule {
    var value: Int {
        _ = make("madeByRule")
        return 1
    }
}
