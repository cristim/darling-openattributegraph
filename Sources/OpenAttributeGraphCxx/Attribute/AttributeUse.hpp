//
//  AttributeUse.hpp
//  OpenAttributeGraphCxx

#ifndef AttributeUse_hpp
#define AttributeUse_hpp

#include <OpenAttributeGraph/OAGAttribute.h>

// Implemented with the attributes (OAGAttribute.cpp).
//
// Running rules and callbacks hold pointers into bodies and values; they are uses. `keep` is the attribute whose value
// is about to be handed to the caller.
void OAGAttributesBeginUse();
void OAGAttributesEndUse(OAGAttribute keep);

namespace OAG {
struct AttributeUse {
    AttributeUse() { OAGAttributesBeginUse(); }
    ~AttributeUse() { OAGAttributesEndUse(OAGAttributeNil); }
    AttributeUse(const AttributeUse &) = delete;
    AttributeUse &operator=(const AttributeUse &) = delete;
};
}

#endif /* AttributeUse_hpp */
