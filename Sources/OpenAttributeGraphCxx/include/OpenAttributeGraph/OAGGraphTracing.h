//
//  OAGGraphTracing.h
//  OpenAttributeGraphCxx

#ifndef OAGGraphTracing_hpp
#define OAGGraphTracing_hpp

#include <OpenAttributeGraph/OAGBase.h>
#include <OpenAttributeGraph/OAGGraph.h>
#include <OpenAttributeGraph/OAGUniqueID.h>

typedef OAG_OPTIONS(uint32_t, OAGGraphTraceOptions) {
    OAGGraphTraceOptionsEnabled = 1 << 0,
    OAGGraphTraceOptionsFull = 1 << 1,
    OAGGraphTraceOptionsBacktrace = 1 << 2,
    OAGGraphTraceOptionsPrepare = 1 << 3,
    OAGGraphTraceOptionsCustom = 1 << 4,
    OAGGraphTraceOptionsAll = 1 << 5,
} OAG_SWIFT_NAME(OAGGraphRef.TraceOptions);

typedef struct OAGTrace *OAGTraceRef;

OAG_ASSUME_NONNULL_BEGIN

OAG_IMPLICIT_BRIDGING_ENABLED

OAG_EXTERN_C_BEGIN

// Open gap: no trace is written to a file. The StartTracing functions, OAGGraphStopTracing and OAGGraphSyncTracing do
// nothing, and OAGGraphCopyTracePath returns null.

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
void OAGGraphStartTracing(_Nullable OAGGraphRef graph, OAGGraphTraceOptions options) OAG_SWIFT_NAME(OAGGraphRef.startTracing(_:options:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
void OAGGraphStartTracing2(_Nullable OAGGraphRef graph, OAGGraphTraceOptions options, _Nullable CFArrayRef subsystems) OAG_SWIFT_NAME(OAGGraphRef.startTracing(_:flags:subsystems:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
void OAGGraphStopTracing(_Nullable OAGGraphRef graph) OAG_SWIFT_NAME(OAGGraphRef.stopTracing(_:));

// A trace is an OAGTrace (OAGTrace.h), not copied: it has to stay until its end_trace. Callbacks run on the causing
// thread with no lock held, and must not retain the graph passed. Removal does not wait for calls on other threads.
// The caller of a function that runs callbacks must hold the graph until it returns. A trace belongs to the graph, not
// to the handle added through: each handle invalidated or released (releasing one of several: not measured) sends
// destroy_graph with it, and end_trace follows the last one. begin_trace and end_trace get the handle of the causing
// call; macOS passes another one for shared graphs and on invalidation.

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
OAGUniqueID OAGGraphAddTrace(OAGGraphRef graph, const OAGTraceRef trace, void *_Nullable context)
OAG_SWIFT_NAME(OAGGraphRef.addTrace(self:_:context:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
void OAGGraphRemoveTrace(OAGGraphRef graph, OAGUniqueID trace_id) OAG_SWIFT_NAME(OAGGraphRef.removeTrace(self:traceID:));

// Ends the trace of an earlier call, then begins this one. Those of OAGGraphAddTrace stay. A null trace is an error.
OAG_EXPORT
OAG_REFINED_FOR_SWIFT
void OAGGraphSetTrace(OAGGraphRef graph, const OAGTraceRef _Nullable trace, void *_Nullable context);

// Removes the trace of OAGGraphSetTrace.
OAG_EXPORT
OAG_REFINED_FOR_SWIFT
void OAGGraphResetTrace(OAGGraphRef graph);

// Unconfirmed signature.
OAG_EXPORT
OAG_REFINED_FOR_SWIFT
void OAGGraphSyncTracing(OAGGraphRef graph);

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
bool OAGGraphIsTracingActive(OAGGraphRef graph);

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
CFStringRef _Nullable OAGGraphCopyTracePath(OAGGraphRef _Nullable graph);

OAG_EXTERN_C_END

OAG_IMPLICIT_BRIDGING_DISABLED

OAG_ASSUME_NONNULL_END

#endif /* OAGGraphTracing_hpp */
