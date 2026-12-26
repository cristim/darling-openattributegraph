//
//  OAGGraphTracing.mm
//  OpenAttributeGraphCxx

#include <OpenAttributeGraph/OAGGraphTracing.h>
#include <OpenAttributeGraph/OAGTrace.h>
#include <OpenAttributeGraphCxx/Graph/Graph.hpp>
#include <OpenAttributeGraphCxx/Misc/assert.hpp>
#include "../Attribute/AttributeUse.hpp"
#include <algorithm>
#include <deque>
#include <optional>
#include <pthread.h>
#include <string>

namespace {
struct Registration {
    OAGUniqueID id;
    const OAG::Graph *graph;
    // The handle added to. Its registrations are removed before it goes away.
    OAGGraphRef ref;
    // The caller's struct, not a copy: only read while registered, and only as far as its level goes.
    const OAGTrace *trace;
    void *context;
    // Added with OAGGraphSetTrace.
    bool set;
};

// Never held during a callback.
pthread_mutex_t tracesLock = PTHREAD_MUTEX_INITIALIZER;
// Oldest first. Guarded by tracesLock.
std::vector<Registration> &registrations = *new std::vector<Registration>;

struct NamedEvent {
    std::string name;
    std::optional<std::string> subsystem;
};
// Never shrinks, so that the strings stay where they are. Guarded by tracesLock.
std::deque<NamedEvent> &namedEvents = *new std::deque<NamedEvent>;

const NamedEvent *named_event(uint32_t event_id) {
    pthread_mutex_lock(&tracesLock);
    const NamedEvent *event = event_id != 0 && event_id <= namedEvents.size() ? &namedEvents[event_id - 1] : nullptr;
    pthread_mutex_unlock(&tracesLock);
    return event;
}

// What a callback reads is no input of the running rule.
class CallbackScope {
    const void *subgraph = nullptr;
    bool modified = false;
    const OAGAttribute outer = OAGGraphExchangeUpdatingAttribute(OAGAttributeNil, &subgraph, &modified);
public:
    ~CallbackScope() { OAGGraphExchangeUpdatingAttribute(outer, &subgraph, &modified); }
};

// Newest first. A trace added by a callback misses this call, and a removed one is skipped.
template <class Body> void deliver(const OAG::Graph *graph, Body body) {
    std::vector<Registration> snapshot;
    pthread_mutex_lock(&tracesLock);
    for (const Registration &entry : registrations) {
        if (entry.graph == graph) snapshot.push_back(entry);
    }
    pthread_mutex_unlock(&tracesLock);
    const CallbackScope scope;
    for (auto entry = snapshot.rbegin(); entry != snapshot.rend(); ++entry) {
        pthread_mutex_lock(&tracesLock);
        const bool registered = std::any_of(registrations.begin(), registrations.end(),
                                            [&](const Registration &other) { return other.id == entry->id; });
        pthread_mutex_unlock(&tracesLock);
        if (registered) body(*entry);
    }
}

// Oldest first, one at a time: an end_trace may remove the next one itself.
template <class Predicate> void end_traces(Predicate matches) {
    const CallbackScope scope;
    for (;;) {
        pthread_mutex_lock(&tracesLock);
        const auto found = std::find_if(registrations.begin(), registrations.end(), matches);
        if (found == registrations.end()) {
            pthread_mutex_unlock(&tracesLock);
            return;
        }
        const Registration entry = *found;
        registrations.erase(found);
        pthread_mutex_unlock(&tracesLock);
        if (entry.trace->end_trace != nullptr) entry.trace->end_trace(entry.context, entry.ref);
    }
}

void end_set_traces(const OAG::Graph *graph) {
    end_traces([graph](const Registration &entry) { return entry.set && entry.graph == graph; });
}

OAGUniqueID add_trace(OAGGraphRef graph, const OAGTrace *trace, void *context, bool set) {
    const OAGUniqueID id = OAGMakeUniqueID();
    // A context that is going away takes no trace: it would get no end_trace.
    if (graph->context.is_closing()) return id;
    pthread_mutex_lock(&tracesLock);
    registrations.push_back({id, &graph->context.get_graph(), graph, trace, context, set});
    pthread_mutex_unlock(&tracesLock);
    const CallbackScope scope;
    if (trace->begin_trace != nullptr) trace->begin_trace(context, graph);
    return id;
}

// Keeps the handle while callbacks may drop the caller's last reference. A closing one may be in its deallocation.
class GraphRetain {
    const OAGGraphRef graph;
public:
    explicit GraphRetain(OAGGraphRef ref) : graph(ref->context.is_closing() ? nullptr : ref) {
        if (graph != nullptr) CFRetain(graph);
    }
    ~GraphRetain() {
        if (graph != nullptr) CFRelease(graph);
    }
};
}

// destroy_graph goes to every trace of the graph, end_trace only to those added to this handle.
void OAGTracesCloseContext(OAGGraphRef graph) {
    // A callback may invalidate the context again: only the first call tells the traces.
    if (graph->context.is_closing()) return;
    graph->context.set_closing();
    deliver(&graph->context.get_graph(), [graph](const Registration &entry) {
        if (entry.trace->destroy_graph != nullptr) entry.trace->destroy_graph(entry.context, graph);
    });
    end_traces([graph](const Registration &entry) { return entry.ref == graph; });
}

namespace OAG {
void Graph::trace_assertion_failure(bool remove, const char *format, ...) OAG_NOEXCEPT {
    // TODO
}
} /* OAG */

void OAGGraphStartTracing(_Nullable OAGGraphRef graph, OAGGraphTraceOptions options) {
    OAGGraphStartTracing2(graph, options, NULL);
}

void OAGGraphStartTracing2(_Nullable OAGGraphRef graph, OAGGraphTraceOptions options, _Nullable CFArrayRef array) {
    // TODO
}

void OAGGraphStopTracing(_Nullable OAGGraphRef graph) {
    // TODO
}

OAGUniqueID OAGGraphAddTrace(OAGGraphRef graph, const OAGTraceRef trace, void *context) {
    if (graph->context.isInvalid()) {
        OAG::precondition_failure("invalidated graph");
    }
    return add_trace(graph, trace, context, false);
}

// The graph may be invalidated here and in OAGGraphResetTrace: the other contexts' traces remain.
void OAGGraphRemoveTrace(OAGGraphRef graph, OAGUniqueID trace_id) {
    const OAG::Graph *data = &graph->context.get_graph();
    end_traces([=](const Registration &entry) { return entry.id == trace_id && entry.graph == data; });
}

void OAGGraphSetTrace(OAGGraphRef graph, const OAGTraceRef trace, void *context) {
    if (trace == nullptr) {
        OAG::precondition_failure("null trace");
    }
    if (graph->context.isInvalid()) {
        OAG::precondition_failure("invalidated graph");
    }
    const GraphRetain retain(graph);
    end_set_traces(&graph->context.get_graph());
    add_trace(graph, trace, context, true);
}

void OAGGraphResetTrace(OAGGraphRef graph) {
    end_set_traces(&graph->context.get_graph());
}

void OAGGraphSyncTracing(OAGGraphRef graph) {}

bool OAGGraphIsTracingActive(OAGGraphRef graph) {
    if (graph->context.isInvalid()) return false;
    const OAG::Graph *data = &graph->context.get_graph();
    pthread_mutex_lock(&tracesLock);
    const bool result = std::any_of(registrations.begin(), registrations.end(),
                                    [data](const Registration &entry) { return entry.graph == data; });
    pthread_mutex_unlock(&tracesLock);
    return result;
}

CFStringRef OAGGraphCopyTracePath(OAGGraphRef graph) {
    return nullptr;
}

bool OAGGraphTraceEventEnabled(OAGGraphRef graph, uint32_t event_id) {
    if (graph->context.isInvalid()) return false;
    const GraphRetain retain(graph);
    bool enabled = false;
    deliver(&graph->context.get_graph(), [&](const Registration &entry) {
        if (enabled || entry.trace->events < OAGTraceEventsNamed) return;
        if (entry.trace->named_event_enabled != nullptr) {
            enabled = entry.trace->named_event_enabled(entry.context, event_id);
        }
    });
    return enabled;
}

void OAGGraphAddTraceEvent(OAGGraphRef graph, const char *name, const void *value, OAGTypeID type) {
    if (graph->context.isInvalid()) return;
    const GraphRetain retain(graph);
    deliver(&graph->context.get_graph(), [=](const Registration &entry) {
        if (entry.trace->events < OAGTraceEventsCustom || entry.trace->custom_event == nullptr) return;
        entry.trace->custom_event(entry.context, graph, name, value, type);
    });
}

void OAGGraphAddNamedTraceEvent(OAGGraphRef graph, uint32_t event_id, uint32_t arg_count, const void *args,
                                CFDataRef data, uint32_t arg6) {
    if (graph->context.isInvalid()) return;
    const GraphRetain retain(graph);
    deliver(&graph->context.get_graph(), [=](const Registration &entry) {
        if (entry.trace->events < OAGTraceEventsNamed || entry.trace->named_event == nullptr) return;
        entry.trace->named_event(entry.context, graph, event_id, arg_count, args, data, arg6);
    });
}

uint32_t OAGGraphRegisterNamedTraceEvent(const char *name, const char *subsystem) {
    NamedEvent event{name, std::nullopt};
    if (subsystem != nullptr) event.subsystem = subsystem;
    pthread_mutex_lock(&tracesLock);
    namedEvents.push_back(std::move(event));
    const auto event_id = static_cast<uint32_t>(namedEvents.size());
    pthread_mutex_unlock(&tracesLock);
    return event_id;
}

const char *OAGGraphGetTraceEventName(uint32_t event_id) {
    const NamedEvent *event = named_event(event_id);
    return event != nullptr ? event->name.c_str() : nullptr;
}

const char *OAGGraphGetTraceEventSubsystem(uint32_t event_id) {
    const NamedEvent *event = named_event(event_id);
    return event != nullptr && event->subsystem ? event->subsystem->c_str() : nullptr;
}
