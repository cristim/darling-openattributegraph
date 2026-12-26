//
//  OAGTreeElement.h
//  OpenAttributeGraphCxx

#ifndef OAGTreeElement_h
#define OAGTreeElement_h

#include <OpenAttributeGraph/OAGBase.h>
#include <OpenAttributeGraph/OAGGraph.h>
#include <OpenAttributeGraph/OAGTypeID.h>

OAG_ASSUME_NONNULL_BEGIN

OAG_IMPLICIT_BRIDGING_ENABLED

// A handle of a record in the tree of a subgraph (OAGSubgraphGetTreeRoot). It is a number, never reused and never
// dereferenced: once its record is gone it reads as an empty one, where Apple's framework leaves it dangling.
typedef const struct OAGTreeElementStorage * OAGTreeElement OAG_SWIFT_STRUCT OAG_SWIFT_NAME(TreeElement);

// Lists the children there were when it was made, the newest first.
typedef struct {
    OAGTreeElement _Nullable element;
    uint64_t last;
    // Unused: the struct is larger than 16 bytes, so that it is returned through memory as on macOS.
    uint64_t reserved;
} OAGTreeElementChildIterator OAG_SWIFT_NAME(TreeElementChildIterator);

OAG_EXTERN_C_BEGIN

// OAGAttributeNil if it has none.
OAG_EXPORT
OAG_REFINED_FOR_SWIFT
OAGAttribute OAGTreeElementGetValue(OAGTreeElement element) OAG_SWIFT_NAME(getter:OAGTreeElement._value(self:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
_Nullable OAGTypeID OAGTreeElementGetType(OAGTreeElement element) OAG_SWIFT_NAME(getter:OAGTreeElement.type(self:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
uint32_t OAGTreeElementGetFlags(OAGTreeElement element) OAG_SWIFT_NAME(getter:OAGTreeElement.flags(self:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
_Nullable OAGTreeElement OAGTreeElementGetParent(OAGTreeElement element) OAG_SWIFT_NAME(getter:OAGTreeElement.parent(self:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
OAGTreeElementChildIterator OAGTreeElementMakeChildIterator(OAGTreeElement element) OAG_SWIFT_NAME(getter:OAGTreeElement.children(self:));

OAG_EXPORT
OAG_REFINED_FOR_SWIFT
_Nullable OAGTreeElement OAGTreeElementGetNextChild(OAGTreeElementChildIterator *iterator) OAG_SWIFT_NAME(OAGTreeElementChildIterator.next(self:));

// Gave the same list as OAGTreeElementGetNextChild in every case measured.
OAG_EXPORT
OAG_REFINED_FOR_SWIFT
_Nullable OAGTreeElement OAGTreeElementGetNextChild2(OAGTreeElementChildIterator *iterator) OAG_SWIFT_NAME(OAGTreeElementChildIterator._nextLocal(self:));

OAG_EXTERN_C_END

OAG_IMPLICIT_BRIDGING_DISABLED

OAG_ASSUME_NONNULL_END

#endif /* OAGTreeElement_h */
