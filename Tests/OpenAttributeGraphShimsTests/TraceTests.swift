//
//  TraceTests.swift
//  OpenAttributeGraphShimsTests

import Foundation
import OpenAttributeGraphShims
import Testing

private final class TraceLog {
    var calls: [String] = []
    var graphs: [ObjectIdentifier: String] = [:]

    func take() -> [String] {
        defer { calls = [] }
        return calls
    }
}

/// A trace and its context, never freed: a graph may call them until it is released.
private final class Tracer {
    let name: String
    let log: TraceLog
    let trace = UnsafeMutablePointer<OAGTrace>.allocate(capacity: 1)
    /// Run by the next call of that kind.
    var actions: [String: () -> Void] = [:]
    var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    init(_ name: String, _ log: TraceLog) {
        self.name = name
        self.log = log
        var value = OAGTrace()
        value.begin_trace = { Tracer.record($0, "begin", $1) }
        value.end_trace = { Tracer.record($0, "end", $1) }
        value.destroy_graph = { Tracer.record($0, "destroy", $1) }
        trace.initialize(to: value)
        _ = Unmanaged.passRetained(self)
    }

    static func record(_ context: UnsafeMutableRawPointer?, _ call: String, _ graph: Graph) {
        let tracer = Unmanaged<Tracer>.fromOpaque(context!).takeUnretainedValue()
        let graphName = tracer.log.graphs[ObjectIdentifier(graph)].map { " \($0)" } ?? ""
        tracer.log.calls.append("\(tracer.name) \(call)\(graphName)")
        tracer.actions.removeValue(forKey: call)?()
    }

    @discardableResult
    func add(to graph: Graph) -> UniqueID {
        graph.addTrace(trace, context: context)
    }

    func set(on graph: Graph) {
        __OAGGraphSetTrace(graph, trace, context)
    }
}

@MainActor
@Suite(.enabled(if: attributeGraphVendor == .oag))
struct TraceTests {
    private let log = TraceLog()

    @Test
    func addedTracesBeginAndEnd() {
        let graph = Graph()
        let shared = Graph(shared: graph)
        let a = Tracer("A", log)
        #expect(!__OAGGraphIsTracingActive(graph))
        let id = a.add(to: graph)
        #expect(__OAGGraphIsTracingActive(shared))
        #expect(!__OAGGraphIsTracingActive(Graph()))
        Graph().removeTrace(traceID: id)
        #expect(log.take() == ["A begin"])
        shared.removeTrace(traceID: id)
        graph.removeTrace(traceID: id)
        #expect(log.take() == ["A end"])
        #expect(!__OAGGraphIsTracingActive(graph))
        #expect(__OAGGraphCopyTracePath(graph) == nil)
    }

    @Test
    func setTraceReplacesOnlyTheSetOne() {
        let graph = Graph()
        let (a, b, c) = (Tracer("A", log), Tracer("B", log), Tracer("C", log))
        let id = a.add(to: graph)
        b.set(on: graph)
        c.set(on: graph)
        __OAGGraphResetTrace(graph)
        graph.removeTrace(traceID: id)
        #expect(log.take() == ["A begin", "B begin", "B end", "C begin", "C end", "A end"])
    }

    @Test
    func invalidationTellsAllBeforeItEndsThem() {
        let graph = Graph()
        Tracer("A", log).add(to: graph)
        Tracer("B", log).set(on: graph)
        graph.invalidate()
        #expect(log.take() == ["A begin", "B begin", "B destroy", "A destroy", "A end", "B end"])
    }

    @Test
    func invalidationOfASharedContext() {
        let graph = Graph()
        let shared = Graph(shared: graph)
        log.graphs = [ObjectIdentifier(graph): "first", ObjectIdentifier(shared): "shared"]
        Tracer("A", log).add(to: graph)
        Tracer("B", log).add(to: shared)
        _ = log.take()
        shared.invalidate()
        #expect(log.take() == ["B destroy shared", "A destroy shared"])
        #expect(__OAGGraphIsTracingActive(graph))
        graph.invalidate()
        #expect(log.take() == ["B destroy first", "A destroy first", "A end first", "B end first"])
    }

    @Test
    func releaseEndsTheTraceWithTheLastContext() {
        var graph: Graph? = Graph()
        var shared: Graph? = Graph(shared: graph!)
        Tracer("A", log).add(to: shared!)
        // Optimized code may release each of them before its nil.
        shared = nil
        graph = nil
        #expect(log.take() == ["A begin", "A destroy", "A destroy", "A end"])
    }

    @Test
    func endMaySetItsTraceAgain() {
        let graph = Graph()
        let (a, b) = (Tracer("A", log), Tracer("B", log))
        a.set(on: graph)
        func again() {
            a.actions["end"] = {
                again()
                a.set(on: graph)
            }
        }
        again()
        _ = log.take()
        __OAGGraphResetTrace(graph)
        #expect(log.take() == ["A end", "A begin"])
        b.set(on: graph)
        #expect(log.take() == ["A end", "A begin", "B begin"])
        a.actions = [:]
    }

    @Test
    func beginAndEndMayChangeTraces() {
        let graph = Graph()
        let (a, b) = (Tracer("A", log), Tracer("B", log))
        var other: UniqueID?
        a.actions["begin"] = { other = b.add(to: graph) }
        let id = a.add(to: graph)
        a.actions["end"] = { graph.removeTrace(traceID: other!) }
        graph.removeTrace(traceID: id)
        #expect(log.take() == ["A begin", "B begin", "A end", "B end"])
    }

    @Test
    func destroyMayInvalidateRemoveAndAdd() {
        let graph = Graph()
        let (a, b, c) = (Tracer("A", log), Tracer("B", log), Tracer("C", log))
        a.add(to: graph)
        let id = b.add(to: graph)
        c.add(to: graph)
        _ = log.take()
        c.actions["destroy"] = {
            graph.removeTrace(traceID: id)
            Tracer("late", log).add(to: graph)
            graph.invalidate()
        }
        graph.invalidate()
        #expect(log.take() == ["C destroy", "B end", "A destroy", "A end", "C end"])
    }

    #if os(Linux) || os(macOS)
    @Test
    func settingNoTraceIsAnError() async {
        await #expect(processExitsWith: .signal(SIGABRT)) {
            __OAGGraphSetTrace(Graph(), nil, nil)
        }
    }
    #endif
}
