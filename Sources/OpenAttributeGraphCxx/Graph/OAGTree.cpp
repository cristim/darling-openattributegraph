//
//  OAGTree.cpp
//  OpenAttributeGraphCxx

#include "OAGTree.hpp"
#include <OpenAttributeGraph/OAGAttribute.h>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace {
struct Element {
    uintptr_t parent;
    OAGAttribute value;
    OAGTypeID type;
    uint32_t flags;
};

struct Tree {
    OAGSubgraphRef subgraph;
    uintptr_t current = 0;
    std::vector<uintptr_t> elements;
};

std::mutex treeLock;
// Apart from the trees, which may outlive their subgraph while a deferral lasts.
std::unordered_map<OAGSubgraphRef, uint64_t> records;
std::unordered_map<uint64_t, Tree> trees;
std::unordered_map<uintptr_t, Element> elements;
uint64_t lastRecord = 0;
uintptr_t lastID = 0;

// Called with treeLock held, as are the other `_locked` ones.
Tree *find_tree_locked(OAGSubgraphRef subgraph) {
    const auto record = records.find(subgraph);
    return record != records.end() ? &trees.at(record->second) : nullptr;
}

// An empty element for a handle whose record is gone.
Element read_element(OAGTreeElement element) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const auto it = elements.find(reinterpret_cast<uintptr_t>(element));
    return it != elements.end() ? it->second : Element{0, OAGAttributeNil, nullptr, 0};
}

OAGTreeElement handle(uintptr_t id) {
    return reinterpret_cast<OAGTreeElement>(id);
}
}

void OAGTreeBeginElement(OAGSubgraphRef subgraph, bool mayCreate, OAGAttribute value, OAGTypeID type, uint32_t flags) {
    const std::lock_guard<std::mutex> lock(treeLock);
    Tree *tree = find_tree_locked(subgraph);
    if (tree == nullptr) {
        if (!mayCreate) return;
        records[subgraph] = ++lastRecord;
        tree = &trees[lastRecord];
        tree->subgraph = subgraph;
    }
    const uintptr_t id = ++lastID;
    elements.emplace(id, Element{tree->current, value, type, flags});
    tree->elements.push_back(id);
    tree->current = id;
}

void OAGTreeEndElement(OAGSubgraphRef subgraph) {
    const std::lock_guard<std::mutex> lock(treeLock);
    Tree *tree = find_tree_locked(subgraph);
    if (tree == nullptr) return;
    // The first element stays current.
    const uintptr_t parent = elements.at(tree->current).parent;
    if (parent != 0) tree->current = parent;
}

OAGTreeElement OAGTreeGetRoot(OAGSubgraphRef subgraph) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Tree *tree = find_tree_locked(subgraph);
    return tree != nullptr ? handle(tree->current) : nullptr;
}

uint64_t OAGTreeGetRecord(OAGSubgraphRef subgraph) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const auto record = records.find(subgraph);
    return record != records.end() ? record->second : 0;
}

void OAGTreeForget(uint64_t record) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const auto tree = trees.find(record);
    if (tree == trees.end()) return;
    for (uintptr_t id : tree->second.elements) elements.erase(id);
    const auto current = records.find(tree->second.subgraph);
    if (current != records.end() && current->second == record) records.erase(current);
    trees.erase(tree);
}

void OAGTreeDetach(OAGSubgraphRef subgraph) {
    const std::lock_guard<std::mutex> lock(treeLock);
    records.erase(subgraph);
}

OAGAttribute OAGTreeElementGetValue(OAGTreeElement element) {
    return read_element(element).value;
}

OAGTypeID OAGTreeElementGetType(OAGTreeElement element) {
    return read_element(element).type;
}

uint32_t OAGTreeElementGetFlags(OAGTreeElement element) {
    return read_element(element).flags;
}

OAGTreeElement OAGTreeElementGetParent(OAGTreeElement element) {
    return handle(read_element(element).parent);
}
