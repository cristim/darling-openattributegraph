//
//  OAGTree.cpp
//  OpenAttributeGraphCxx

#include "OAGTree.hpp"
#include <OpenAttributeGraph/OAGAttribute.h>
#include <algorithm>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

std::atomic<size_t> OAGTreeCount{0};

namespace {
struct Element {
    uintptr_t parent;
    OAGAttribute value;
    OAGTypeID type;
    uint32_t flags;
    // In listing order from the last key down (see child_key).
    std::map<uint64_t, uintptr_t> children;
    // Both oldest first.
    std::vector<uintptr_t> values;
    std::vector<OAGAttribute> nodes;
};

struct Value {
    OAGAttribute value;
    OAGTypeID type;
    std::optional<std::string> key;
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
std::unordered_map<uintptr_t, Value> values;
uint64_t lastRecord = 0;
uintptr_t lastID = 0;

// The one place that decides the order of the children: a higher key is listed first.
constexpr uint64_t kOwnChild = uint64_t(1) << 63;
uint64_t child_key(uintptr_t id) { return kOwnChild | id; }

// Called with treeLock held, as are the other `_locked` ones.
Tree *find_tree_locked(OAGSubgraphRef subgraph) {
    const auto record = records.find(subgraph);
    return record != records.end() ? &trees.at(record->second) : nullptr;
}

Element *find_element_locked(OAGTreeElement element) {
    const auto it = elements.find(reinterpret_cast<uintptr_t>(element));
    return it != elements.end() ? &it->second : nullptr;
}

// `read` of the element, or `none` for a handle whose record is gone.
template <typename T, typename Read>
T read_value(OAGTreeValue value, T none, Read read) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const auto it = values.find(reinterpret_cast<uintptr_t>(value));
    return it != values.end() ? read(it->second) : none;
}

template <typename T, typename Read>
T read_element(OAGTreeElement element, T none, Read read) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Element *found = find_element_locked(element);
    return found != nullptr ? read(*found) : none;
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
        OAGTreeCount.store(trees.size(), std::memory_order_relaxed);
    }
    const uintptr_t id = ++lastID;
    elements.emplace(id, Element{tree->current, value, type, flags, {}, {}, {}});
    if (tree->current != 0) elements.at(tree->current).children.emplace(child_key(id), id);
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

void OAGTreeAddElementValue(OAGSubgraphRef subgraph, OAGAttribute value, OAGTypeID type, const char *key,
                            uint32_t flags) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Tree *tree = find_tree_locked(subgraph);
    if (tree == nullptr) return;
    const uintptr_t id = ++lastID;
    // Apple's framework ends the process for a null key.
    values.emplace(id, Value{value, type, key != nullptr ? std::optional<std::string>(key) : std::nullopt, flags});
    elements.at(tree->current).values.push_back(id);
}

void OAGTreeAddNode(OAGSubgraphRef subgraph, OAGAttribute attribute) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Tree *tree = find_tree_locked(subgraph);
    if (tree != nullptr) elements.at(tree->current).nodes.push_back(attribute);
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
    for (uintptr_t id : tree->second.elements) {
        for (uintptr_t value : elements.at(id).values) values.erase(value);
        elements.erase(id);
    }
    const auto current = records.find(tree->second.subgraph);
    if (current != records.end() && current->second == record) records.erase(current);
    trees.erase(tree);
    OAGTreeCount.store(trees.size(), std::memory_order_relaxed);
}

void OAGTreeDetach(OAGSubgraphRef subgraph) {
    const std::lock_guard<std::mutex> lock(treeLock);
    records.erase(subgraph);
}

OAGAttribute OAGTreeElementGetValue(OAGTreeElement element) {
    return read_element(element, OAGAttributeNil, [](const Element &found) { return found.value; });
}

OAGTypeID OAGTreeElementGetType(OAGTreeElement element) {
    return read_element(element, OAGTypeID(nullptr), [](const Element &found) { return found.type; });
}

uint32_t OAGTreeElementGetFlags(OAGTreeElement element) {
    return read_element(element, uint32_t(0), [](const Element &found) { return found.flags; });
}

OAGTreeElement OAGTreeElementGetParent(OAGTreeElement element) {
    return read_element(element, OAGTreeElement(nullptr), [](const Element &found) { return handle(found.parent); });
}

OAGTreeElementChildIterator OAGTreeElementMakeChildIterator(OAGTreeElement element) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Element *found = find_element_locked(element);
    if (found == nullptr) return {element, 0, 0};
    // Above the own children there are now, so that later ones are left out.
    const uint64_t newest = found->children.empty() ? 0 : found->children.rbegin()->first;
    return {element, std::max(kOwnChild, newest + 1), 0};
}

OAGTreeElement OAGTreeElementGetNextChild(OAGTreeElementChildIterator *iterator) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Element *element = find_element_locked(iterator->element);
    if (element == nullptr) return nullptr;
    auto child = element->children.lower_bound(iterator->last);
    if (child == element->children.begin()) return nullptr;
    --child;
    iterator->last = child->first;
    return handle(child->second);
}

OAGTreeElement OAGTreeElementGetNextChild2(OAGTreeElementChildIterator *iterator) {
    return OAGTreeElementGetNextChild(iterator);
}

OAGTreeElementNodeIterator OAGTreeElementMakeNodeIterator(OAGTreeElement element) {
    return {element, 0};
}

OAGAttribute OAGTreeElementGetNextNode(OAGTreeElementNodeIterator *iterator) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Element *element = find_element_locked(iterator->element);
    if (element == nullptr || iterator->next >= element->nodes.size()) return OAGAttributeNil;
    return element->nodes[iterator->next++];
}

OAGTreeElementValueIterator OAGTreeElementMakeValueIterator(OAGTreeElement element) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Element *found = find_element_locked(element);
    return {element, found != nullptr ? found->values.size() : 0};
}

OAGTreeValue OAGTreeElementGetNextValue(OAGTreeElementValueIterator *iterator) {
    const std::lock_guard<std::mutex> lock(treeLock);
    const Element *element = find_element_locked(iterator->element);
    if (element == nullptr || iterator->remaining == 0) return nullptr;
    return reinterpret_cast<OAGTreeValue>(element->values[--iterator->remaining]);
}

OAGTypeID OAGTreeValueGetType(OAGTreeValue value) {
    return read_value(value, OAGTypeID(nullptr), [](const Value &found) { return found.type; });
}

OAGAttribute OAGTreeValueGetValue(OAGTreeValue value) {
    return read_value(value, OAGAttributeNil, [](const Value &found) { return found.value; });
}

const char *OAGTreeValueGetKey(OAGTreeValue value) {
    return read_value(value, static_cast<const char *>(nullptr),
                      [](const Value &found) { return found.key ? found.key->c_str() : nullptr; });
}

uint32_t OAGTreeValueGetFlags(OAGTreeValue value) {
    return read_value(value, uint32_t(0), [](const Value &found) { return found.flags; });
}
