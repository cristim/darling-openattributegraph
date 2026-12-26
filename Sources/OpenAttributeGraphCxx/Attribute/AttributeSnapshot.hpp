//
//  AttributeSnapshot.hpp
//  OpenAttributeGraphCxx

#ifndef AttributeSnapshot_hpp
#define AttributeSnapshot_hpp

#include <OpenAttributeGraph/OAGAttribute.h>
#include <string>
#include <vector>

// Plain data taken under the attribute lock: type names and objects are made after it is released.
namespace OAG {
namespace swift {
class metadata;
}

struct InputSnapshot {
    // As the rule read it: maybe an offset or indirect attribute. `node` is its source, whose types these are.
    OAGAttribute id;
    OAGAttribute node;
    // Of `id` in `node`.
    uint64_t offset;
    const swift::metadata * _Nullable bodyType;
    const swift::metadata * _Nullable valueType;
    bool changed;
};

struct FrameSnapshot {
    OAGAttribute id;
    // Graph::id of the rule.
    uint64_t graph;
    const swift::metadata * _Nonnull bodyType;
    const swift::metadata * _Nonnull valueType;
    std::vector<InputSnapshot> inputs;
};

// `rule` is one of Graph::running_rules().
FrameSnapshot snapshot_frame(OAGAttribute rule);

struct EdgeSnapshot {
    // The attribute read, or the indirect one it was read through, and the offset in that.
    OAGAttribute source;
    uint64_t offset;
    // Read through an offset or indirect attribute.
    bool through;
    bool changed;
};

struct NodeSnapshot {
    OAGAttribute id;
    uint32_t typeFlags;
    const swift::metadata * _Nonnull bodyType;
    const swift::metadata * _Nonnull valueType;
    // Copies that the graph snapshot owns. None of a running rule's body, which it may be mutating.
    void * _Nullable body;
    void * _Nullable value;
    bool hasValue;
    bool stale;
    bool updating;
    std::vector<EdgeSnapshot> inputs;
};

struct IndirectSnapshot {
    OAGAttribute id;
    EdgeSnapshot source;
};

struct GraphSnapshot {
    // Newest first.
    std::vector<NodeSnapshot> nodes;
    std::vector<IndirectSnapshot> indirects;

    GraphSnapshot() = default;
    GraphSnapshot(GraphSnapshot &&) = default;
    GraphSnapshot(const GraphSnapshot &) = delete;
    // Destroys the copies, which can run any deinitializer.
    ~GraphSnapshot();
};

class Graph;
// Invalidated attributes are left out. Values are copied only with `values`.
GraphSnapshot snapshot_graph(const Graph &graph, bool values);

// The default of "truncation-limit".
constexpr size_t kTruncationLimit = 1024;
// The "graph/dot" text. It runs Swift code, so no lock may be held.
std::string dot_description(const GraphSnapshot &snapshot, size_t limit);
} /* OAG */

#endif /* AttributeSnapshot_hpp */
