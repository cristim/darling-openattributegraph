//
//  AttributeSnapshot.hpp
//  OpenAttributeGraphCxx

#ifndef AttributeSnapshot_hpp
#define AttributeSnapshot_hpp

#include <OpenAttributeGraph/OAGAttribute.h>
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
} /* OAG */

#endif /* AttributeSnapshot_hpp */
