//
//  TreeElementProbe2.swift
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
    if function == "AGTreeElementMakeChildIterator" { // measured in p29: written through a hidden pointer
        symbol(function, Indirect.self)(buffer, handle)
        return (buffer, "indirect")
    }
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

private func setOwnerRaw(_ subgraph: Subgraph, _ owner: UInt32) {
    typealias F = @convention(c) (Handle, UInt32) -> Void
    symbol("AGSubgraphSetTreeOwner", F.self)(pointer(subgraph), owner)
}

private func both(_ handle: Handle?) -> String {
    guard let handle else { return "nil" }
    return "next=\(children(handle).map(valueName)) next2=\(localChildren(handle).map(valueName))"
}

@MainActor
@Suite(.enabled(if: compatibilityTestEnabled), .serialized)
struct UpdateProbe {
    // r1: read the element itself, not the element above it.
    @Test func g_r01_readback() {
        let (graph, s) = scene()
        s.apply {
            let a = make("a"), b = make("b")
            element(a, 0xffff_fff1) { add(b, "k", 0xffff_fff2) }
        }
        guard let r = root(s), let a = children(r).first, let v = values(a).first else { return probe("r01", "nothing") }
        let type = { (f: String, h: Handle) in link(f, h).map { UnsafeRawPointer($0) == raw(Int.self) ? "Int" : "other" } ?? "nil" }
        probe("r01.readback", "\(dump(a)) type=\(type("AGTreeElementGetType", a)) valueType=\(type("AGTreeValueGetType", v))"
            + " rootType=\(type("AGTreeElementGetType", r)) parentIsRoot=\(parent(a) == r)")
        withExtendedLifetime((graph, s)) {}
    }

    @Test func g_r02_keys() {
        let (graph, s) = scene()
        let text = strdup("key")!
        s.apply {
            let a = make("a")
            element(a) { addRaw(a, text); add(a, "dup"); add(a, "dup", 1); add(a, "") }
        }
        text.pointee = CChar(UInt8(ascii: "X"))
        guard let r = root(s), let a = children(r).first else { return probe("r02", "nothing") }
        probe("r02.keys", "\(values(a).map(describeValue)) samePointer=\(values(a).last.map { key($0) == UnsafePointer(text) } ?? false)")
        withExtendedLifetime((graph, s)) {}
    }

    // r3: how several owned subgraphs and own children are ordered, and where the two ways to walk differ.
    @Test func g_r03_order() {
        let (graph, top) = scene()
        let one = Subgraph(graph: graph), two = Subgraph(graph: graph), three = Subgraph(graph: graph)
        var n1: Attribute<Int>!, n2: Attribute<Int>!
        top.apply {
            element(make("a")) { n1 = make("n1"); element(make("e1")); n2 = make("n2"); element(make("e2")) }
        }
        setOwner(three, n2); setOwner(one, n1); setOwner(two, n1)
        let a = children(root(top)!).first!
        probe("r03.owned", "\(dump(a)) \(both(a))")
        top.addChild(two); top.addChild(one); top.addChild(three)
        probe("r03.added", both(a))
        record(in: one, "x"); record(in: two, "y")
        probe("r03.recorded", "\(dump(a)) roots=\([one, two, three].map { describe(root($0)) }) same=\(children(a).contains(root(one)!))")
        withExtendedLifetime((graph, top, one, two, three)) {}
    }

    // r4: a subgraph owned by a node of another owned subgraph.
    @Test func g_r04_nested() {
        let (graph, top, child, _, n, _) = family()
        let deep = Subgraph(graph: graph)
        setOwner(child, n)
        let c = record(in: child, "c")
        setOwner(deep, c)
        record(in: deep, "d")
        let r = root(top)!
        probe("r04.nested", "\(dump(r)) top:\(both(r)) a:\(both(children(r).first)) child:\(both(root(child))) deep:\(both(root(deep)))")
        withExtendedLifetime((graph, top, child, deep)) {}
    }

    // r5: the owned subgraph has an element open.
    @Test func g_r05_open() {
        let (graph, top, child, _, n, _) = family()
        setOwner(child, n)
        child.apply { begin(make("open")) }
        let a = children(root(top)!).first!
        probe("r05.open", "\(both(a)) childRoot=\(describe(root(child))) childRootParent=\(describe(root(child).flatMap(parent)))")
        withExtendedLifetime((graph, top, child)) {}
    }

    // r6: the owner set while an element is open.
    @Test func g_r06_ownerWhileOpen() {
        let (graph, top, child, _, n, _) = family()
        var o: Attribute<Int>!
        child.apply { o = make("open"); begin(o) }
        setOwner(child, n)
        let while_ = "\(dump(root(child))) parent=\(describe(root(child).flatMap(parent)))"
        child.apply { end(o) }
        probe("r06.ownerWhileOpen", "open: \(while_) closed: \(dump(root(child))) a:\(both(children(root(top)!).first))")
        withExtendedLifetime((graph, top, child)) {}
    }

    @Test func g_r07_ownerChanged() {
        let (graph, top, child, _, n, lone) = family()
        setOwner(child, n); setOwner(child, lone)
        probe("r07.changed", dump(root(top)))
        setOwnerRaw(child, 2)
        probe("r07.cleared", "\(dump(root(top))) child=\(dump(root(child)))")
        withExtendedLifetime((graph, top, child)) {}
    }

    // r8: a subgraph owned by its own node.
    @Test func g_r08_self() {
        let (graph, s) = scene()
        let c = record(in: s, "c")
        setOwner(s, c)
        probe("r08.self", "calling")
        probe("r08.self", both(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // r9: the owner's subgraph or the owned one goes away while handles are read.
    @Test func g_r09_ownerGone() {
        let (graph, top, child, _, n, _) = family()
        setOwner(child, n)
        record(in: child, "c")
        top.invalidate()
        probe("r09.ownerGone", dump(root(child)))
        withExtendedLifetime((graph, top, child)) {}
    }

    // r10: recording turned on after the subgraph exists, then an owner is set.
    @Test func g_r10_late() {
        setenv("AG_TREE", "0", 1)
        alarm(20)
        let graph = Graph(), s = Subgraph(graph: graph)
        s.apply { _ = make("early") }
        probe("r10.off", "root=\(describe(root(s)))")
        s.apply { add(make("v"), "k") }
        probe("r10.valueOff", "root=\(describe(root(s)))")
        Subgraph.setShouldRecordTree()
        s.apply { let a = make("a"), b = make("b"); element(a) { element(b) }; element(make("c")) }
        probe("r10.on", dump(root(s)))
        withExtendedLifetime((graph, s)) {}
    }

    // r11: which subgraph a node belongs to when the owner is an offset of a node.
    @Test func g_r11_offsetOwner() {
        let (graph, top, child, _, n, _) = family()
        let offset = top.apply { named(n.unsafeOffset(at: 0, as: Int.self), "nOffset") }
        setOwner(child, offset)
        probe("r11.offsetOwner", dump(root(top)))
        withExtendedLifetime((graph, top, child)) {}
    }

    // r12: a pointer rule or a cached value made while an element is open.
    @Test func g_r12_iterators() {
        let (graph, s) = scene()
        s.apply { element(make("a")) { add(make("v1"), "1"); _ = make("n1") } }
        let a = children(root(s)!).first!
        let values = iterator("AGTreeElementMakeValueIterator", a).0, nodes = iterator("AGTreeElementMakeNodeIterator", a).0
        typealias V = @convention(c) (Handle) -> Handle?
        typealias N = @convention(c) (Handle) -> UInt32
        let nextValue = symbol("AGTreeElementGetNextValue", V.self), nextNode = symbol("AGTreeElementGetNextNode", N.self)
        let ends = "\(nextValue(values) != nil) \(nextValue(values) == nil) \(nextValue(values) == nil) nodes \(name(nextNode(nodes))) \(name(nextNode(nodes))) \(nextNode(nodes)) \(nextNode(nodes))"
        probe("r12.ends", ends)
        withExtendedLifetime((graph, s)) {}
    }
}
