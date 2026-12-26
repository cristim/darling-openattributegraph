//
//  GraphDescription.cpp
//  OpenAttributeGraphCxx

#include <OpenAttributeGraph/OAGGraphDescription.h>
#include <OpenAttributeGraph/OAGGraph.h>
#include <OpenAttributeGraphCxx/Graph/Graph.hpp>
#include <OpenAttributeGraphCxx/Misc/assert.hpp>
#include <OpenAttributeGraphCxx/Runtime/metadata.hpp>
#include "../Attribute/AttributeSnapshot.hpp"

namespace {
void append(CFMutableStringRef text, const char *part) {
    CFStringAppendCString(text, part, kCFStringEncodingUTF8);
}

void append_type(CFMutableStringRef text, const OAG::swift::metadata * _Nullable type) {
    if (type != nullptr) type->append_description(text);
    else append(text, "?");
}

// "536 External<Int> -> Int"
void append_attribute(CFMutableStringRef text, OAGAttribute attribute,
                      const OAG::swift::metadata * _Nullable bodyType,
                      const OAG::swift::metadata * _Nullable valueType) {
    CFStringAppendFormat(text, nullptr, CFSTR("%u "), attribute);
    append_type(text, bodyType);
    append(text, " -> ");
    append_type(text, valueType);
}
}

CFStringRef OAGGraphCopyStackDescription(long max_frames) {
    CFMutableStringRef text = CFStringCreateMutable(CFAllocatorGetDefault(), 0);
    const auto rules = OAG::Graph::running_rules();
    // As on macOS, 0 counts as 1 and -1, here any negative number, is all.
    const size_t limit = max_frames == 0 ? 1 : static_cast<size_t>(max_frames);
    for (size_t i = 0; i < rules.size() && i < limit; ++i) {
        const auto frame = OAG::snapshot_frame(rules[i]);
        CFStringAppendFormat(text, nullptr, CFSTR("  #%zu: "), i);
        append_attribute(text, frame.id, frame.bodyType, frame.valueType);
        append(text, "\n");
        // Only the innermost frame lists its inputs.
        if (i != 0 || frame.inputs.empty()) continue;
        // GUESS: the probe showed the words "inputs" and "changed" only as patterns of lower-case letters.
        append(text, "  -- inputs:\n");
        for (const auto &input : frame.inputs) {
            append(text, "    ");
            append_attribute(text, input.id, input.bodyType, input.valueType);
            append(text, input.changed ? ", changed\n" : "\n");
        }
        append(text, "  --\n");
    }
    return text;
}

