//
//  OAGTree.hpp
//  OpenAttributeGraphCxx

#ifndef OAGTree_hpp
#define OAGTree_hpp

#include <OpenAttributeGraph/OAGSubgraph.h>
#include <stdint.h>

// The trees of the subgraphs (OAGTree.cpp), each with one current element to record into. Their lock is a leaf, so
// attributeLock and linksLock may be held. An invalid subgraph gets no new tree.

// A new element below the current one, which it replaces.
void OAGTreeBeginElement(OAGSubgraphRef subgraph, bool mayCreate, OAGAttribute value, OAGTypeID _Nullable type, uint32_t flags);
void OAGTreeEndElement(OAGSubgraphRef subgraph);
// Added to the current element, if the subgraph has one.
void OAGTreeAddElementValue(OAGSubgraphRef subgraph, OAGAttribute value, OAGTypeID _Nullable type,
                            const char *_Nullable key, uint32_t flags);
OAGTreeElement _Nullable OAGTreeGetRoot(OAGSubgraphRef subgraph);
// The record of the tree of the subgraph, 0 if it has none.
uint64_t OAGTreeGetRecord(OAGSubgraphRef subgraph);
// Removes the record with its elements.
void OAGTreeForget(uint64_t record);
// The address of the subgraph is free for another one, while its record may stay.
void OAGTreeDetach(OAGSubgraphRef subgraph);

#endif /* OAGTree_hpp */
