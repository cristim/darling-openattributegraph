//
//  GraphDescription.mm
//  OpenAttributeGraphCxx

#include <OpenAttributeGraph/OAGGraphDescription.h>
#include <OpenAttributeGraph/OAGGraph.h>
#include <OpenAttributeGraphCxx/Graph/Graph.hpp>
#include <OpenAttributeGraphCxx/Misc/assert.hpp>
#include "../Attribute/AttributeSnapshot.hpp"

#if OAG_OBJC_FOUNDATION

#include <Foundation/Foundation.h>

const CFStringRef OAGDescriptionFormat = CFSTR("format");
const CFStringRef OAGDescriptionIncludeValues = CFSTR("include-values");
const CFStringRef OAGDescriptionTruncationLimit = CFSTR("truncation-limit");
const CFStringRef OAGDescriptionMaxFrames = CFSTR("max-frames");

// Graph.swift: the metatype as a retained object.
extern "C" const void *OAGSwiftCopyTypeObject(const void *type);

namespace {
::id _Nullable type_object(const OAG::swift::metadata * _Nullable type) {
    return type != nullptr ? CFBridgingRelease(OAGSwiftCopyTypeObject(type)) : nil;
}

// "stack/frame": nil outside an update, and empty without a frame at "frame_index".
NSDictionary * _Nullable frame_description(const OAG::Graph * _Nullable graph, NSDictionary *options) {
    const auto rules = OAG::Graph::running_rules();
    if (rules.empty()) return nil;
    NSNumber *number = options[@"frame_index"];
    if (number == nil || number.integerValue < 0 || number.unsignedIntegerValue >= rules.size()) return @{};
    const auto frame = OAG::snapshot_frame(rules[number.unsignedIntegerValue]);
    if (graph != nullptr && graph->id != frame.graph) OAG::precondition_failure("frame of another graph");

    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    result[@"index"] = @(number.longLongValue);
    result[@"node-id"] = @(static_cast<long long>(frame.id));
    result[@"self-type"] = type_object(frame.bodyType);
    result[@"value-type"] = type_object(frame.valueType);
    NSMutableArray *inputs = [NSMutableArray array];
    for (const auto &input : frame.inputs) {
        NSMutableDictionary *entry = [NSMutableDictionary dictionary];
        entry[@"id"] = @(static_cast<long long>(input.id));
        entry[@"node"] = @(static_cast<long long>(input.node));
        if (input.id != input.node) entry[@"offset"] = @(static_cast<long long>(input.offset));
        entry[@"self-type"] = type_object(input.bodyType);
        entry[@"value-type"] = type_object(input.valueType);
        if (input.changed) entry[@"changed"] = @YES;
        [inputs addObject:entry];
    }
    if (inputs.count != 0) result[@"inputs"] = inputs;
    return result;
}

size_t truncation_limit(NSDictionary *options) {
    NSNumber *number = options[(__bridge NSString *)OAGDescriptionTruncationLimit];
    return number != nil ? number.unsignedIntegerValue : OAG::kTruncationLimit;
}

bool includes_values(NSDictionary *options) {
    return [options[(__bridge NSString *)OAGDescriptionIncludeValues] boolValue];
}
}

CFTypeRef OAG::Graph::description(const Graph * _Nullable graph, NSDictionary* dic) {
    if ([dic[(__bridge NSString *)OAGDescriptionFormat] isEqual:@"stack/frame"]) {
        NSDictionary *frame = frame_description(graph, dic);
        return frame != nil ? CFAutorelease(CFBridgingRetain(frame)) : NULL;
    }
    if ([dic[(__bridge NSString *)OAGDescriptionFormat] isEqual:(__bridge NSString *)OAGDescriptionFormatDot]) {
        if (graph == nullptr) return NULL;
        const auto snapshot = OAG::snapshot_graph(*graph, includes_values(dic));
        const auto text = OAG::dot_description(snapshot, truncation_limit(dic));
        return CFAutorelease(CFBridgingRetain([NSMutableString stringWithUTF8String:text.c_str()]));
    }
    // TODO: "graph/dict", an NSMutableDictionary.
    return NULL;
}

#endif /* OAG_OBJC_FOUNDATION */

CFTypeRef OAGGraphDescription(OAGGraphRef graph, CFDictionaryRef options) {
    #if OAG_OBJC_FOUNDATION
    if (graph == nullptr) {
        return OAG::Graph::description(nullptr, (__bridge NSDictionary*)options);
    }
    if (graph->context.isInvalid()) {
        OAG::precondition_failure("invalidated graph");
    }
    return OAG::Graph::description(&graph->context.get_graph(), (__bridge NSDictionary*)options);
    #else
    return nullptr;
    #endif
}

void OAGGraphArchiveJSON(char const * _Nullable name) {
    #if OAG_OBJC_FOUNDATION
    OAG::Graph::write_to_file(nullptr, name, 0);
    #endif
}

void OAGGraphArchiveJSON2(char const * _Nullable name, uint8_t options) {
    #if OAG_OBJC_FOUNDATION
    OAG::Graph::write_to_file(nullptr, name, options);
    #endif
}
