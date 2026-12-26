//
//  OAGAttribute.cpp
//  OpenAttributeGraphCxx

#include <OpenAttributeGraph/OAGAttribute.h>
#include <OpenAttributeGraph/OAGComparison.h>
#include <OpenAttributeGraph/OAGSubgraph.h>
#include "AttributeSnapshot.hpp"
#include "AttributeUse.hpp"
#include "../Graph/OAGTree.hpp"
#include "../Graph/Trace.hpp"
#include <OpenAttributeGraphCxx/Attribute/AttributeID.hpp>
#include <OpenAttributeGraphCxx/Data/ClosureFunction.hpp>
#include <OpenAttributeGraphCxx/Graph/Graph.hpp>
#include <OpenAttributeGraphCxx/Misc/assert.hpp>
#include <OpenAttributeGraphCxx/Runtime/metadata.hpp>
#include <algorithm>
#include <cstdlib>
#include <optional>
#include <pthread.h>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

const OAGAttribute OAGAttributeNil = OAGAttribute(OAG::AttributeID::Kind::Null);

extern "C" const void *OAGSwiftRuleValueMetadata(long index);
extern "C" const void *OAGSwiftRuleBodyMetadata(long index);
extern "C" uint32_t OAGSwiftRuleFlags(long index);
extern "C" void OAGSwiftUpdateRule(long index, void *body, OAGAttribute attribute);
extern "C" void OAGSwiftDestroyBody(long index, void *body);
extern "C" void OAGSwiftRetainRuleType(long index);
extern "C" void OAGSwiftReleaseRuleType(long index);
extern "C" char *OAGSwiftCopyValueDescription(const void *type, const void *value);
extern "C" const void *OAGSwiftMainThreadHandlerGraph();
extern "C" void OAGSwiftRunOnMainThread(void (*function)(const void *context), const void *context);
// Implemented with the subgraphs (OAGSubgraph.cpp).
bool OAGSubgraphIsInvalidated(OAGSubgraphRef subgraph);
OAGGraphRef OAGSubgraphFindGraph(OAGSubgraphRef subgraph, OAG::Graph **data);

namespace {
thread_local OAGAttribute updatingAttribute = OAGAttributeNil;
// The rule being updated was evaluated before and is evaluated again because an input of it changed.
thread_local bool updatingAttributeWasStale = false;
// The current subgraph when that evaluation started, only ever compared; null inside Subgraph.apply.
thread_local const void *updatingSubgraph = nullptr;
// The rule whose evaluation is innermost, also while OAGGraphWithUpdate reads and outputs for another attribute.
thread_local OAGAttribute runningRule = OAGAttributeNil;
}

OAGAttribute OAGGraphGetCurrentAttribute(void) {
    return updatingAttribute;
}

// Used by the Swift side of this library (Graph.swift) when a rule runs through a main thread handler, possibly on
// another thread: makes `attribute` the attribute being updated on the calling thread and returns the previous one,
// and swaps `subgraph` with the current subgraph recorded for it and `rule` with the running rule.
extern "C" OAGAttribute OAGGraphExchangeUpdatingAttribute(OAGAttribute attribute, const void **subgraph,
                                                          OAGAttribute *rule) {
    std::swap(updatingSubgraph, *subgraph);
    std::swap(runningRule, *rule);
    return std::exchange(updatingAttribute, attribute);
}

// Used by Subgraph.apply (Subgraph.swift) with null, so that the applied subgraph owns what the body creates even if
// it was already current. Returns the previous value to restore.
extern "C" const void *OAGGraphExchangeUpdatingSubgraph(const void *subgraph) {
    return std::exchange(updatingSubgraph, subgraph);
}

// True while a rule that has a value from an earlier evaluation is evaluated again because an input changed. Rules
// read it (with `changed` and `hasValue`) to decide whether to redo their work, including work that depends on state
// the graph does not see, such as the boxes of dynamic properties.
bool OAGGraphCurrentAttributeWasModified(void) {
    return updatingAttributeWasStale;
}

namespace {
// The generation of an input when the owner last saw it, the update of that, and the generation the owner had seen
// before that update.
struct Seen {
    uint64_t generation = 0;
    uint64_t update = 0;
    uint64_t previousGeneration = 0;

    // Called once the owner has seen `current` in `ownerUpdate`. Every read in one update gets the same answer:
    // changed since the owner's earlier updates.
    bool observe(uint64_t current, uint64_t ownerUpdate) {
        if (update != ownerUpdate) {
            update = ownerUpdate;
            previousGeneration = generation;
        }
        generation = current;
        return previousGeneration != current;
    }
};

// What a rule read. Offset attributes are told apart by their source and the bytes they cover, not by their id: a rule
// can create a new one for the same member in every update.
struct ReadKey {
    OAGAttribute attribute;
    uint64_t offset;
    // kWhole when the attribute itself was read.
    uint64_t size;

    bool operator==(const ReadKey &other) const {
        return attribute == other.attribute && offset == other.offset && size == other.size;
    }
};
constexpr uint64_t kWhole = UINT64_MAX;

struct ObservedGeneration {
    OAGAttribute owner;
    // What the owner read last: the attribute itself, or one with an offset or an indirect one that leads to it.
    OAGAttribute readAs;
    ReadKey key;
    ObservedGeneration *next;
    // By reading the value, and by reading it or asking OAGGraphAnyInputsChanged, which does not show the value.
    Seen read;
    Seen known;
    // Added with OAGGraphAddInput: an input whether or not the owner reads it.
    bool explicitInput = false;
    // The latest update of the owner in which it read this while running, or was told that there is no value.
    uint64_t readItself = 0;
    // The update of the owner in which a read for it last handed the value out, also while it was not running, and
    // the one in which anyInputsChanged reported a change.
    uint64_t handed = 0;
    uint64_t heard = 0;
};

struct StoredAttribute {
    OAGAttribute id;
    const OAG::swift::metadata *type;
    void *storage;
    bool hasValue;
    long ruleIndex;
    void *body;
    const OAG::swift::metadata *bodyType;
    bool updating;
    // Rules must evaluate on first read and after inputs change. Their initialized
    // output remains available during evaluation, including when a stateful rule
    // compares with or keeps its previous output.
    bool needsEvaluation;
    OAGAttribute parent;
    OAGAttribute dependency;
    uint64_t offset;
    uint64_t generation;
    ObservedGeneration *observers;
    OAGSubgraphRef subgraph;
    OAGGraphRef graph;
    StoredAttribute *next;
    OAGAttribute defaultSource = OAGAttributeNil;
    // The flags set with OAGGraphSetFlags (SwiftUI marks attributes as transactional, removable, ...).
    uint8_t flags = 0;
    // The rule ran since the attribute was created or its value was last invalidated, whether or not it produced a
    // value. Together with needsEvaluation it tells a subgraph update which flagged attributes still have to run.
    bool evaluated = false;
    // The subgraph of the attribute was invalidated: the attribute no longer takes part in subgraph updates and is
    // destroyed as soon as nothing is in use.
    bool subgraphInvalid = false;
    // `graph` was invalidated or released: the value is not kept when the attribute is destroyed.
    bool graphDestroyed = false;
    // Holds a value set from outside. Its body, if it does anything, runs only without a value or after an invalidation.
    bool external = false;
    // Number of the latest evaluation of the rule, the running one while it is updating.
    uint64_t update = 0;
    // The number of the evaluation before that one.
    uint64_t previousUpdate = 0;
    // The inputs of the rule: each attribute it observes, with its record in that attribute's observers.
    std::vector<std::pair<StoredAttribute *, ObservedGeneration *>> inputs;
    // What OAGGraphGetAttributeInfo hands out; created on first use and kept for the life of the attribute.
    OAGAttributeType *typeInfo = nullptr;
    // The attribute is destroyed with this subgraph (see adopt_locked). Usually `subgraph`; offset and indirect
    // attributes have none and report their source's.
    OAGSubgraphRef ownerSubgraph = nullptr;
    // _destroySelf of the body was called.
    bool selfDestroyed = false;
    // The graph behind `graph`, which unlike it is never freed.
    OAG::Graph *data = nullptr;
    // The number of bytes an offset attribute covers, 0 if it was created without one.
    uint64_t size = 0;
    // Made by OAGGraphReadCachedAttribute, and the hash of its body.
    bool cached = false;
    long cacheHash = 0;
    // The evaluation that was cancelled, until a later one runs to its end.
    uint64_t cancelledUpdate = 0;
    // The rule whose evaluation read this one and led to the latest evaluation.
    OAGAttribute reader = OAGAttributeNil;
    // It had a value when the latest evaluation started.
    bool hadValue = false;
    // The body was mutated and no evaluation has run to its end since.
    bool bodyModified = false;
    // The latest walk of invalidateObservers that came here.
    uint64_t visitedInWalk = 0;
};

pthread_mutex_t attributeLock = PTHREAD_MUTEX_INITIALIZER;
StoredAttribute *attributes = nullptr;
// Running rule evaluations and callbacks, on all threads.
uint32_t attributeUses = 0;
bool destructionPending = false;
bool destroyingAttributes = false;
// A destruction round was passed to a main thread handler that has not returned yet.
bool handingOver = false;
uint64_t updateCount = 0;

// A trace event that arose with attributeLock held: an attribute got dirty, or, with an input, an edge.
struct PendingEvent {
    const OAG::Graph *graph;
    OAGAttribute attribute;
    OAGAttribute input;
};
thread_local std::vector<PendingEvent> pendingEvents;

void unlock_attributes() {
    pthread_mutex_unlock(&attributeLock);
    if (pendingEvents.empty()) return;
    // Taken first: a callback may use the graph and come here again.
    std::vector<PendingEvent> events;
    events.swap(pendingEvents);
    for (const PendingEvent &event : events) {
        if (event.input == OAGAttributeNil) {
            OAG::trace::emit(event.graph, &OAGTrace::set_dirty, event.attribute, true);
        } else {
            OAG::trace::emit(event.graph, &OAGTrace::add_edge, event.attribute, event.input, 0u);
        }
    }
}

// Ids are consecutive multiples of kAttributeIDStride and never reused, so a lookup, which every read and write does,
// is an index into this table. Slot 0 belongs to no attribute, and destroyed ones leave theirs empty. Never destroyed:
// threads may still use the graph while the process exits.
constexpr uint32_t kAttributeIDStride = 4;
std::vector<StoredAttribute *> &attributeTable = *new std::vector<StoredAttribute *>{nullptr};

StoredAttribute *findAttribute(OAGAttribute id) {
    const size_t value = static_cast<size_t>(id);
    const size_t index = value / kAttributeIDStride;
    if (value % kAttributeIDStride != 0 || index >= attributeTable.size()) return nullptr;
    return attributeTable[index];
}

// Called with attributeLock held. Gives the attribute its id and makes it findable.
void registerAttribute(StoredAttribute *entry) {
    entry->id = static_cast<OAGAttribute>(attributeTable.size() * kAttributeIDStride);
    attributeTable.push_back(entry);
    entry->next = attributes;
    attributes = entry;
}

// Called with attributeLock held, for every new value and every signal.
void count_change_locked(StoredAttribute *entry) {
    ++entry->generation;
    if (entry->data != nullptr) ++entry->data->changes;
}

// A value taken out of an attribute to be destroyed once attributeLock is released: destroying a value can run
// arbitrary deinitializers (releasing a Swift object whose deinit invalidates a subgraph, for one), and those use the
// graph, so they must not run under the lock.
struct TakenValue {
    const OAG::swift::metadata *type = nullptr;
    void *buffer = nullptr;
    void destroy() {
        if (buffer == nullptr) return;
        type->vw_destroy(reinterpret_cast<swift::OpaqueValue *>(buffer));
        free(buffer);
        buffer = nullptr;
    }
};

// What strong reads still get of a destroyed attribute until the graph is destroyed: its last value, or, for an offset
// or indirect one, what it read through.
// A rule destroyed without a value has nothing to keep, so a strong read of it aborts, also when invalidateValue or
// mutateBody(invalidating: true) dropped the value first. Upstream never destroys attributes and would run the rule.
struct LeftValue {
    TakenValue value;
    OAGGraphRef graph;
    OAGAttribute parent = OAGAttributeNil;
    uint64_t offset = 0;
    uint64_t size = kWhole;
};
std::unordered_map<OAGAttribute, LeftValue> &leftValues = *new std::unordered_map<OAGAttribute, LeftValue>;

TakenValue allocate_value(const OAG::swift::metadata *type) {
    const auto *witnesses = type->getValueWitnesses();
    TakenValue value;
    value.type = type;
    if (posix_memalign(&value.buffer, std::max<size_t>(witnesses->getAlignment(), sizeof(void *)),
                       std::max<size_t>(witnesses->getStride(), 1)) != 0) {
        OAG::precondition_failure("attribute value allocation failure");
    }
    return value;
}

TakenValue take_value(const OAG::swift::metadata *type, void *storage) {
    TakenValue taken = allocate_value(type);
    type->vw_initializeWithTake(reinterpret_cast<swift::OpaqueValue *>(taken.buffer),
                                reinterpret_cast<swift::OpaqueValue *>(storage));
    return taken;
}

TakenValue copy_value(const OAG::swift::metadata *type, void *storage) {
    TakenValue copy = allocate_value(type);
    type->vw_initializeWithCopy(reinterpret_cast<swift::OpaqueValue *>(copy.buffer),
                                reinterpret_cast<swift::OpaqueValue *>(storage));
    return copy;
}

// Called with attributeLock held. Moves the value of the attribute out (the attribute has no value afterwards).
TakenValue take_value_locked(StoredAttribute *entry) {
    if (!entry->hasValue) return {};
    entry->hasValue = false;
    return take_value(entry->type, entry->storage);
}

// Called with attributeLock held. What is left of a destroyed offset or indirect attribute, or null.
const LeftValue *find_left_link(OAGAttribute attribute) {
    const auto left = leftValues.find(attribute);
    return left != leftValues.end() && left->second.parent != OAGAttributeNil ? &left->second : nullptr;
}

// Called with attributeLock held. What `id` reads through, destroyed attributes included, and the offset in it. The
// parent is nil at the end of the chain.
std::pair<OAGAttribute, uint64_t> parent_of_locked(OAGAttribute id) {
    if (const auto *entry = findAttribute(id)) return {entry->parent, entry->offset};
    if (const auto *left = find_left_link(id)) return {left->parent, left->offset};
    return {OAGAttributeNil, 0};
}

// Called with attributeLock held. The end of the chain that `id` reads through, and the offset in it.
std::pair<OAGAttribute, uint64_t> find_source_locked(OAGAttribute id) {
    uint64_t offset = 0;
    for (auto step = parent_of_locked(id); step.first != OAGAttributeNil; step = parent_of_locked(id)) {
        id = step.first;
        offset += step.second;
    }
    return {id, offset};
}

// Called with attributeLock held. The attribute that keeps the record of a read of `id`: the end of the chain, or once
// that is destroyed the last indirect attribute on the way that is left, which may get another source. Null if neither.
StoredAttribute *record_holder_locked(OAGAttribute id) {
    StoredAttribute *holder = nullptr;
    for (; id != OAGAttributeNil; id = parent_of_locked(id).first) {
        auto *entry = findAttribute(id);
        if (entry != nullptr && (entry->parent == OAGAttributeNil || entry->defaultSource != OAGAttributeNil)) {
            holder = entry;
        }
    }
    return holder;
}

// Called with attributeLock held. The attribute that an offset or indirect one stands for, or the attribute itself;
// null if that is destroyed.
StoredAttribute *resolve_locked(OAGAttribute id) {
    return findAttribute(find_source_locked(id).first);
}

// Where the value of an attribute is stored: offset and indirect attributes use the storage of their source.
struct ValuePlace {
    StoredAttribute *owner;
    void *address;
};

// Called with attributeLock held.
ValuePlace find_value_place(OAGAttribute attribute) {
    const auto [source, offset] = find_source_locked(attribute);
    auto *owner = findAttribute(source);
    return {owner, owner != nullptr ? static_cast<char *>(owner->storage) + offset : nullptr};
}

// Called with attributeLock held. True if reading `id` goes through `via`.
bool reads_through_locked(OAGAttribute id, OAGAttribute via) {
    for (; id != via; id = parent_of_locked(id).first) {
        if (id == OAGAttributeNil) return false;
    }
    return true;
}

// Called with attributeLock held. The graph of the attribute whose value `id` reads, destroyed ones included. Nothing if
// there is none, or its graph is destroyed.
std::optional<OAGGraphRef> source_graph_locked(OAGAttribute id) {
    id = find_source_locked(id).first;
    if (const auto *entry = findAttribute(id)) {
        return entry->graphDestroyed ? std::nullopt : std::optional(entry->graph);
    }
    const auto left = leftValues.find(id);
    return left != leftValues.end() ? std::optional(left->second.graph) : std::nullopt;
}

// Called with attributeLock held.
ReadKey read_key(OAGAttribute attribute) {
    ReadKey key{attribute, 0, kWhole};
    for (;;) {
        if (const auto *entry = findAttribute(key.attribute)) {
            // An indirect attribute (one with a default source) stands for itself, as its source can change.
            if (entry->parent == OAGAttributeNil || entry->defaultSource != OAGAttributeNil) return key;
            if (key.size == kWhole) key.size = entry->size;
            key.offset += entry->offset;
            key.attribute = entry->parent;
        } else if (const auto *link = find_left_link(key.attribute)) {
            // A destroyed one cannot get another source.
            if (key.size == kWhole) key.size = link->size;
            key.offset += link->offset;
            key.attribute = link->parent;
        } else {
            return key;
        }
    }
}

// Called with attributeLock held.
ObservedGeneration *findOrAddObserver(StoredAttribute *input, StoredAttribute *owner, OAGAttribute readAs) {
    const ReadKey key = read_key(readAs);
    auto **cursor = &input->observers;
    while (*cursor != nullptr && ((*cursor)->owner != owner->id || !((*cursor)->key == key))) {
        cursor = &(*cursor)->next;
    }
    if (*cursor == nullptr) {
        *cursor = new ObservedGeneration{owner->id, readAs, key, nullptr};
        owner->inputs.emplace_back(input, *cursor);
        if (OAG::trace::active()) pendingEvents.push_back({input->data, owner->id, input->id});
    }
    (*cursor)->readAs = readAs;
    return *cursor;
}

// Called with attributeLock held. Adds what `record` says to `into`, a record of the same member by the same owner.
void merge_record(ObservedGeneration &into, const ObservedGeneration &record) {
    if (record.read.update > into.read.update) into.read = record.read;
    if (record.known.update > into.known.update) into.known = record.known;
    into.explicitInput = into.explicitInput || record.explicitInput;
    into.readItself = std::max(into.readItself, record.readItself);
    into.handed = std::max(into.handed, record.handed);
    into.heard = std::max(into.heard, record.heard);
}

// Called with attributeLock held, before a record of an input is deleted.
void forget_input_locked(const ObservedGeneration *observer) {
    auto *owner = findAttribute(observer->owner);
    if (owner == nullptr) return;
    auto &inputs = owner->inputs;
    inputs.erase(std::remove_if(inputs.begin(), inputs.end(),
                                [observer](const auto &record) { return record.second == observer; }),
                 inputs.end());
}

// Called with attributeLock held. True if `entry` is `rule` or observes it, also through others.
bool depends_on(StoredAttribute *entry, const StoredAttribute *rule) {
    std::vector<StoredAttribute *> pending{entry};
    std::unordered_set<StoredAttribute *> visited;
    while (!pending.empty()) {
        auto *next = pending.back();
        pending.pop_back();
        if (next == rule) return true;
        if (!visited.insert(next).second) continue;
        // What it was only lent through a context is no value of its own, and no reason to drop an input.
        for (const auto &[input, observer] : next->inputs) {
            if (observer->read.update != 0 || observer->explicitInput) pending.push_back(input);
        }
    }
    return false;
}

// Called with attributeLock held, after an evaluation of the rule. A rule that heard of a change of an input and did
// not read it may have given that input up. It is dropped only if it depends on the rule: the two would make each other
// stale for ever. Any other stays, as the rule may act on the change without reading.
void drop_given_up_inputs(StoredAttribute *rule) {
    auto &inputs = rule->inputs;
    inputs.erase(std::remove_if(inputs.begin(), inputs.end(), [rule](const auto &record) {
        auto [input, observer] = record;
        if (observer->explicitInput || observer->heard != rule->update || observer->handed == rule->update) return false;
        if (!depends_on(input, rule)) return false;
        auto **cursor = &input->observers;
        while (*cursor != observer) cursor = &(*cursor)->next;
        *cursor = observer->next;
        delete observer;
        return true;
    }), inputs.end());
}

// Called with attributeLock held.
void mark_stale_locked(StoredAttribute *rule) {
    if (!rule->needsEvaluation && OAG::trace::active()) {
        pendingEvents.push_back({rule->data, rule->id, OAGAttributeNil});
    }
    rule->needsEvaluation = true;
}

// Called with attributeLock held. A changed input makes every cached rule that
// observed it stale, including rules that depend on those rules transitively.
// `stored`: the source is a rule that stores its own output. It spares an observer that did not add it as an input,
// did not read it in its latest two evaluations, and in the latest one was neither lent it nor told that it changed.
// A value read through another rule's context is that rule's input, so whoever borrowed it is not marked.
void walk_observers(std::vector<StoredAttribute *> pending, const StoredAttribute *storedSource) {
    static uint64_t walks = 0;
    const uint64_t walk = ++walks;
    while (!pending.empty()) {
        auto *input = pending.back();
        pending.pop_back();
        if (input->visitedInWalk == walk) continue;
        input->visitedInWalk = walk;
        for (auto *observer = input->observers; observer != nullptr; observer = observer->next) {
            auto *rule = findAttribute(observer->owner);
            if (rule == nullptr || rule->updating) continue;
            if (input == storedSource && !observer->explicitInput && observer->handed != rule->update &&
                observer->known.update != rule->update && observer->readItself < rule->previousUpdate) {
                continue;
            }
            mark_stale_locked(rule);
            if (rule->visitedInWalk != walk) pending.push_back(rule);
        }
    }
}

void invalidateObservers(StoredAttribute *source, bool stored = false) {
    walk_observers({source}, stored ? source : nullptr);
}

// Called with attributeLock held. Calls `visit` for each attribute that a read of `attribute` records an input in: the
// dependencies on the way to its source, and the source (see record_holder_locked).
template <class Visit> void for_each_input_locked(OAGAttribute attribute, const Visit &visit) {
    StoredAttribute *holder = record_holder_locked(attribute);
    for (;; attribute = parent_of_locked(attribute).first) {
        auto *entry = findAttribute(attribute);
        if (entry != nullptr && entry->storage == nullptr && entry->dependency != OAGAttributeNil) {
            for_each_input_locked(entry->dependency, visit);
        }
        if (parent_of_locked(attribute).first == OAGAttributeNil) break;
    }
    if (holder != nullptr) visit(holder);
}

// Called with attributeLock held. Makes `entry` an input of `owner`, read as `readAs`. With `reading` it is an input of
// that evaluation, else one whatever the rule reads.
void record_input_locked(StoredAttribute *entry, StoredAttribute *owner, OAGAttribute readAs,
                         const StoredAttribute *reading) {
    auto *observer = findOrAddObserver(entry, owner, readAs);
    if (reading == nullptr) {
        observer->explicitInput = true;
        return;
    }
    observer->handed = reading->update;
    if (reading->updating) observer->readItself = reading->update;
    observer->known.observe(entry->generation, reading->update);
}

// Called with attributeLock held. Records what a read of `attribute` would.
void add_input_locked(OAGAttribute attribute, StoredAttribute *owner, OAGAttribute readAs,
                      const StoredAttribute *reading) {
    for_each_input_locked(attribute, [&](StoredAttribute *entry) {
        record_input_locked(entry, owner, readAs, reading);
    });
}

// Called with attributeLock held, after `indirect` got another source. `former` are the inputs that reading its old one
// recorded. An added input that reads through `indirect` and no longer reaches one of them leaves it, unless the rule
// was also handed that value: then the record stays as that of a read.
void forget_former_inputs_locked(const StoredAttribute *indirect, const std::unordered_set<StoredAttribute *> &former) {
    for (auto *input : former) {
        for (auto **cursor = &input->observers; *cursor != nullptr;) {
            auto *observer = *cursor;
            bool reached = !observer->explicitInput || !reads_through_locked(observer->key.attribute, indirect->id);
            if (!reached) {
                for_each_input_locked(observer->key.attribute,
                                      [&](const StoredAttribute *entry) { reached = reached || entry == input; });
            }
            if (!reached && observer->handed == 0) {
                *cursor = observer->next;
                forget_input_locked(observer);
                delete observer;
                continue;
            }
            if (!reached) observer->explicitInput = false;
            cursor = &observer->next;
        }
    }
}

// Called with attributeLock held. Gives an indirect attribute another source: the rules that read through it are
// stale, and what they read counts as changed.
void set_source_locked(StoredAttribute *indirect, OAGAttribute source) {
    StoredAttribute *before = record_holder_locked(indirect->id);
    std::unordered_set<StoredAttribute *> former;
    for_each_input_locked(indirect->parent, [&](StoredAttribute *entry) { former.insert(entry); });
    indirect->parent = source;
    if (before == nullptr) return;
    StoredAttribute *after = record_holder_locked(indirect->id);
    if (after == nullptr) {
        // Without a new source the records stay on the old one.
        after = before;
        former.erase(before);
    }
    std::vector<ObservedGeneration *> moved;
    for (auto **cursor = &before->observers; *cursor != nullptr;) {
        auto *observer = *cursor;
        // Not readAs: that is only the latest way the input was read, and may be destroyed.
        if (!reads_through_locked(observer->key.attribute, indirect->id)) {
            cursor = &observer->next;
            continue;
        }
        *cursor = observer->next;
        moved.push_back(observer);
    }
    // Walked together, so that what several of them lead to is visited once.
    std::vector<StoredAttribute *> stale;
    for (auto *observer : moved) {
        forget_input_locked(observer);
        auto *owner = findAttribute(observer->owner);
        if (owner == nullptr) {
            delete observer;
            continue;
        }
        auto *target = findOrAddObserver(after, owner, observer->readAs);
        ObservedGeneration *next = target->next;
        const bool explicitInput = target->explicitInput || observer->explicitInput;
        const uint64_t handed = std::max(target->handed, observer->handed);
        const uint64_t readItself = std::max(target->readItself, observer->readItself);
        *target = *observer;
        target->next = next;
        target->explicitInput = explicitInput;
        target->handed = handed;
        target->readItself = readItself;
        // No attribute reaches this generation.
        target->read.generation = target->known.generation = UINT64_MAX;
        target->read.previousGeneration = target->known.previousGeneration = UINT64_MAX;
        if (auto *rule = findAttribute(observer->owner); rule != nullptr && !rule->updating) {
            mark_stale_locked(rule);
            stale.push_back(rule);
        }
        // The new source may bring dependencies, which an added input needs: no read of the owner records them.
        if (observer->explicitInput) add_input_locked(indirect->parent, owner, observer->readAs, nullptr);
        delete observer;
    }
    forget_former_inputs_locked(indirect, former);
    walk_observers(std::move(stale), nullptr);
}

// Called with attributeLock held. Cancels a running rule and the rules that are evaluating it: none of them is brought
// up to date, so each stays stale.
void cancel_locked(StoredAttribute *rule) {
    for (; rule != nullptr && rule->updating && rule->cancelledUpdate != rule->update; rule = findAttribute(rule->reader)) {
        rule->cancelledUpdate = rule->update;
        if (rule->data != nullptr) ++rule->data->cancellations;
    }
}

// Called with attributeLock held, after a cancelled evaluation: what it saw for the first time is news again.
void forget_reads_locked(const StoredAttribute *rule) {
    for (const auto &[entry, observer] : rule->inputs) {
        for (Seen *seen : {&observer->read, &observer->known}) {
            if (seen->update == rule->update) seen->generation = seen->previousGeneration;
        }
    }
}

// Called with attributeLock held, after a cancelled evaluation. A rule that ran inside it and read its old value is done,
// and reading that one alone would never ask again.
void recall_readers_locked(const StoredAttribute *rule) {
    for (auto *observer = rule->observers; observer != nullptr; observer = observer->next) {
        auto *owner = findAttribute(observer->owner);
        if (owner == nullptr || owner->updating || owner->update <= rule->update || observer->handed != owner->update) {
            continue;
        }
        mark_stale_locked(owner);
        invalidateObservers(owner);
    }
}

// Cancels the running rule if it has a value to leave in place, and tells whether it is cancelled. One that started
// without a value is never told: its readers would get nothing, so it has to run to its end.
bool cancel_update(bool onlyPastDeadline) {
    pthread_mutex_lock(&attributeLock);
    auto *rule = findAttribute(runningRule);
    const bool cancellable = rule != nullptr && rule->hadValue && rule->hasValue;
    const OAG::Graph *passed = nullptr;
    if (cancellable &&
        (!onlyPastDeadline || (rule->data != nullptr && rule->data->deadline_passed()))) {
        if (onlyPastDeadline && rule->cancelledUpdate != rule->update) passed = rule->data;
        cancel_locked(rule);
    }
    const bool cancelled = cancellable && rule->cancelledUpdate == rule->update;
    unlock_attributes();
    if (passed != nullptr) OAG::trace::emit(passed, &OAGTrace::passed_deadline);
    return cancelled;
}

// Called without attributeLock. Tells the host about an attribute invalidated outside an update. The graph is looked
// up only now: a deinitializer may have released it, which clears the pointer.
void notify_invalidation(OAGAttribute attribute) {
    if (updatingAttribute != OAGAttributeNil) return;
    pthread_mutex_lock(&attributeLock);
    const auto *entry = resolve_locked(attribute);
    const OAGGraphRef graph = entry != nullptr ? entry->graph : nullptr;
    unlock_attributes();
    if (graph != nullptr && !graph->context.isInvalid()) graph->context.notify_invalidation(attribute);
}

// Called with attributeLock held. True if the next read of the attribute runs its rule.
bool is_stale_locked(const StoredAttribute *entry) {
    return (!entry->hasValue || entry->needsEvaluation) && entry->ruleIndex != 0 && entry->body != nullptr &&
        !entry->updating && !entry->selfDestroyed;
}

// Called with attributeLock held. True if the attribute, or a source it reads through, waits to be destroyed.
bool is_invalidated_locked(OAGAttribute id) {
    for (auto *entry = findAttribute(id); entry != nullptr; entry = findAttribute(entry->parent)) {
        if (entry->subgraphInvalid) return true;
    }
    return false;
}

// Called with attributeLock held, for a record taken from a destroyed attribute. It moves to a surviving indirect
// attribute that was read through, so that the owner hears of the next source, or else it is deleted.
void keep_on_holder_locked(ObservedGeneration *observer) {
    auto *owner = findAttribute(observer->owner);
    // A destroyed indirect attribute in the key is named as its link does (see destroy_invalidated_locked).
    const ReadKey key = find_left_link(observer->key.attribute) != nullptr ? read_key(observer->readAs) : observer->key;
    auto *holder = owner != nullptr ? record_holder_locked(key.attribute) : nullptr;
    // A holder without a parent is a source that is still there: the destroyed attribute was only a dependency.
    if (holder == nullptr || holder->parent == OAGAttributeNil) {
        delete observer;
        return;
    }
    for (auto *other = holder->observers; other != nullptr; other = other->next) {
        if (other->owner != observer->owner || !(other->key == key)) continue;
        merge_record(*other, *observer);
        delete observer;
        return;
    }
    observer->key = key;
    observer->next = holder->observers;
    holder->observers = observer;
    owner->inputs.emplace_back(holder, observer);
}

void destroy_attribute(StoredAttribute *entry) {
    if (entry->body != nullptr) {
        entry->bodyType->vw_destroy(reinterpret_cast<swift::OpaqueValue *>(entry->body));
        free(entry->body);
    }
    if (entry->hasValue) entry->type->vw_destroy(reinterpret_cast<swift::OpaqueValue *>(entry->storage));
    free(entry->storage);
    free(entry->typeInfo);
    if (entry->ruleIndex != 0) OAGSwiftReleaseRuleType(entry->ruleIndex);
    if (entry->data != nullptr) --entry->data->nodes;
    delete entry;
}

// Called with attributeLock held.
bool is_pending_in_graph_locked(const void *graph) {
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
        if (entry->subgraphInvalid && entry->graph == graph) return true;
    }
    return false;
}

// Called with attributeLock held, which is released while Swift code runs (_destroySelf and deinitializers). That
// code may invalidate more subgraphs; they are picked up here, and `destroyingAttributes` keeps it from re-entering.
// Entries are only removed here, so the pointers stay valid while the lock is released.
void destroy_invalidated_locked(OAGAttribute keep, const void *handlerGraph = nullptr) {
    if (destroyingAttributes) return;
    destroyingAttributes = true;
    std::vector<StoredAttribute *> batch;
    // `keep` is checked every round: destroy() and deinitializers may invalidate what it reads through.
    // With `handlerGraph`, stops before a round while attributes of that graph wait: they are for its handler.
    while (attributeUses == 0 && destructionPending && !is_invalidated_locked(keep) &&
           !(handlerGraph != nullptr && is_pending_in_graph_locked(handlerGraph))) {
        batch.clear();
        // All bodies first, while the values of the invalidated attributes can still be read. One never evaluated cannot
        // be read once its own destroy() has run.
        for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
            if (!entry->subgraphInvalid || entry->selfDestroyed || entry->body == nullptr) continue;
            batch.push_back(entry);
        }
        if (!batch.empty()) {
            for (auto *entry : batch) {
                // Set just before the call: until then another destroy() may still evaluate this body.
                entry->selfDestroyed = true;
                unlock_attributes();
                OAGSwiftDestroyBody(entry->ruleIndex, entry->body);
                pthread_mutex_lock(&attributeLock);
            }
            continue;
        }
        destructionPending = false;
        // An indirect attribute that outlives its source reads its original one again, as a detached one does, unless
        // that one reads through it by now: then it stays on the destroyed source.
        for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
            if (entry->defaultSource == OAGAttributeNil || entry->subgraphInvalid) continue;
            auto *source = findAttribute(entry->parent);
            if (source != nullptr && source->subgraphInvalid &&
                !reads_through_locked(entry->defaultSource, entry->id)) {
                set_source_locked(entry, entry->defaultSource);
            }
        }
        // A destroyed offset or indirect attribute still reads through to its source. Done while all are findable.
        for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
            if (!entry->subgraphInvalid || entry->parent == OAGAttributeNil) continue;
            if (const auto graph = source_graph_locked(entry->id)) {
                const uint64_t size = entry->defaultSource != OAGAttributeNil ? kWhole : entry->size;
                leftValues.emplace(entry->id, LeftValue{{}, *graph, entry->parent, entry->offset, size});
            }
        }
        std::unordered_set<OAGAttribute> removed;
        for (auto **cursor = &attributes; *cursor != nullptr;) {
            auto *entry = *cursor;
            if (!entry->subgraphInvalid) {
                cursor = &entry->next;
                continue;
            }
            *cursor = entry->next;
            attributeTable[static_cast<size_t>(entry->id) / kAttributeIDStride] = nullptr;
            removed.insert(entry->id);
            batch.push_back(entry);
        }
        OAGTreeForgetAttributes(removed);
        for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
            for (auto **cursor = &entry->observers; *cursor != nullptr;) {
                auto *observer = *cursor;
                if (removed.count(observer->owner) == 0) {
                    // Not readAs: one record stands for every way a member was read, through surviving offsets too.
                    if (removed.count(observer->key.attribute) == 0) {
                        cursor = &observer->next;
                        continue;
                    }
                    // A destroyed indirect attribute still reads this one: the record now names what that does.
                    if (find_left_link(observer->key.attribute) != nullptr &&
                        record_holder_locked(observer->key.attribute) == entry) {
                        const ReadKey key = read_key(observer->readAs);
                        auto *other = entry->observers;
                        while (other != nullptr &&
                               (other == observer || other->owner != observer->owner || !(other->key == key))) {
                            other = other->next;
                        }
                        if (other == nullptr) {
                            observer->key = key;
                            cursor = &observer->next;
                            continue;
                        }
                        merge_record(*other, *observer);
                    }
                }
                *cursor = observer->next;
                forget_input_locked(observer);
                delete observer;
            }
        }
        for (auto *entry : batch) {
            while (entry->observers != nullptr) {
                auto *observer = entry->observers;
                entry->observers = observer->next;
                forget_input_locked(observer);
                keep_on_holder_locked(observer);
            }
            // SwiftUI reads old rules after their subgraph is gone, so the last value stays readable.
            if (entry->hasValue && !entry->graphDestroyed) {
                leftValues.emplace(entry->id, LeftValue{{entry->type, entry->storage}, entry->graph});
                entry->storage = nullptr;
                entry->hasValue = false;
            }
        }
        unlock_attributes();
        for (auto *entry : batch) destroy_attribute(entry);
        pthread_mutex_lock(&attributeLock);
    }
    destroyingAttributes = false;
}

void destroy_invalidated(const void *keep) {
    pthread_mutex_lock(&attributeLock);
    destroy_invalidated_locked(*static_cast<const OAGAttribute *>(keep));
    unlock_attributes();
}

// Called with attributeLock held, for a new attribute and the subgraph current at its creation. Inside a rule, a
// subgraph applied since the evaluation started owns it. Otherwise the rule caches it, so it lives as long as the
// rule, whoever caused the evaluation.
void adopt_locked(StoredAttribute *entry, OAGSubgraphRef current) {
    auto *rule = static_cast<const void *>(current) == updatingSubgraph ? findAttribute(updatingAttribute) : nullptr;
    entry->ownerSubgraph = rule != nullptr ? rule->ownerSubgraph : current;
    // An owner that was already invalidated never marks it. The rule's flag also covers a deallocated subgraph.
    if ((rule != nullptr && rule->subgraphInvalid) ||
        (entry->ownerSubgraph != nullptr && OAGSubgraphIsInvalidated(entry->ownerSubgraph))) {
        entry->subgraphInvalid = true;
        destructionPending = true;
    }
}

// Called with attributeLock held. A rule gives up its value and produces a new one on the next read. An external
// attribute may have nothing to produce one, so it keeps its value and counts as changed.
TakenValue invalidate_value_locked(StoredAttribute *entry) {
    TakenValue taken;
    const bool wasStale = is_stale_locked(entry);
    if (entry->ruleIndex != 0 && !entry->external) {
        taken = take_value_locked(entry);
        entry->evaluated = false;
    } else {
        count_change_locked(entry);
        entry->needsEvaluation = entry->external;
    }
    // Before the observers, which are dirty because of it.
    if (!wasStale && is_stale_locked(entry) && OAG::trace::active()) {
        pendingEvents.push_back({entry->data, entry->id, OAGAttributeNil});
    }
    invalidateObservers(entry);
    return taken;
}

// Called with attributeLock held. A value set from outside stands: a pending run of an external body, which an
// invalidation asks for, must not replace it.
void keep_set_value(StoredAttribute *entry) {
    if (entry->external && !entry->updating) entry->needsEvaluation = false;
}

OAGAttribute create_offset_attribute(OAGAttribute attribute, uint64_t offset, std::optional<uint64_t> size,
                                     OAGAttribute defaultSource = OAGAttributeNil) {
    const OAGSubgraphRef current = OAGSubgraphGetCurrent();
    pthread_mutex_lock(&attributeLock);
    if (findAttribute(attribute) == nullptr && leftValues.count(attribute) == 0) {
        unlock_attributes();
        return OAGAttributeNil;
    }
    auto *entry = new StoredAttribute{0, nullptr, nullptr, false, 0,
                                      nullptr, nullptr, false, false, attribute, OAGAttributeNil, offset,
                                      0, nullptr, nullptr, nullptr, nullptr, defaultSource};
    entry->size = size.value_or(0);
    adopt_locked(entry, current);
    registerAttribute(entry);
    const OAGAttribute id = entry->id;
    // It has no graph of its own.
    const auto *source = resolve_locked(id);
    const OAG::Graph *graph = source != nullptr ? source->data : nullptr;
    unlock_attributes();
    if (graph != nullptr) {
        OAG::trace::emit(graph, defaultSource != OAGAttributeNil ? &OAGTrace::added_indirect_attribute
                                                                 : &OAGTrace::added_attribute, id);
    }
    return id;
}
}

void OAGAttributesBeginUse() {
    pthread_mutex_lock(&attributeLock);
    ++attributeUses;
    unlock_attributes();
}

void OAGAttributesEndUse(OAGAttribute keep) {
    const void *handlerGraph = OAGSwiftMainThreadHandlerGraph();
    pthread_mutex_lock(&attributeLock);
    if (--attributeUses == 0 && destructionPending && !handingOver) {
        // Also a destroy() run here may invalidate attributes of the handler's graph.
        destroy_invalidated_locked(keep, handlerGraph);
        // Not while destroying: a read inside destroy() must not enter the handler again.
        if (handlerGraph != nullptr && !destroyingAttributes && is_pending_in_graph_locked(handlerGraph)) {
            // Set until the handler returns: it may use the graph before it calls the body, or never call it. What it
            // invalidates after the body waits for the next use.
            handingOver = true;
            unlock_attributes();
            OAGSwiftRunOnMainThread(destroy_invalidated, &keep);
            pthread_mutex_lock(&attributeLock);
            handingOver = false;
        }
    }
    unlock_attributes();
}

void OAGAttributesForgetSubgraph(OAGSubgraphRef subgraph) {
    pthread_mutex_lock(&attributeLock);
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
        if (entry->ownerSubgraph == subgraph) entry->ownerSubgraph = nullptr;
        if (entry->subgraph == subgraph) entry->subgraph = entry->ownerSubgraph;
    }
    unlock_attributes();
}

namespace {
void destroy_values(const void *values) {
    for (auto &value : *static_cast<std::vector<TakenValue> *>(const_cast<void *>(values))) value.destroy();
}
}

// Called while the graph is being invalidated or released. Frees what is kept for it, the values through its main thread
// handler if it has one. A released graph is forgotten by its attributes, which may outlive it.
// A deinitializer of such a value must not strongly read another destroyed attribute of the graph: that aborts.
void OAGAttributesForgetGraph(OAGGraphRef graph, bool released) {
    std::vector<TakenValue> values;
    pthread_mutex_lock(&attributeLock);
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
        if (entry->graph != graph) continue;
        entry->graphDestroyed = true;
        // An invalidated graph is still there, and its handler destroys what is pending.
        if (released) entry->graph = nullptr;
    }
    for (auto left = leftValues.begin(); left != leftValues.end();) {
        if (left->second.graph != graph) {
            ++left;
            continue;
        }
        values.push_back(left->second.value);
        left = leftValues.erase(left);
    }
    unlock_attributes();
    if (!values.empty() && OAGSwiftMainThreadHandlerGraph() == graph) OAGSwiftRunOnMainThread(destroy_values, &values);
    // Without a handler, and what a handler did not run.
    destroy_values(&values);
}

// False once the attribute, or a source it reads through, is destroyed.
bool OAGAttributeExists(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    while (entry != nullptr && entry->parent != OAGAttributeNil) entry = findAttribute(entry->parent);
    unlock_attributes();
    return entry != nullptr;
}

#if OPENATTRIBUTEGRAPH_TEST_HOOKS
// The number of attributes observing this one.
extern "C" uint32_t OAGAttributeObserverCountForTesting(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    uint32_t count = 0;
    for (auto *observer = entry != nullptr ? entry->observers : nullptr; observer != nullptr; observer = observer->next) {
        ++count;
    }
    unlock_attributes();
    return count;
}
#endif

OAGAttribute OAGGraphCreateOffsetAttribute(OAGAttribute attribute, long offset) {
    return create_offset_attribute(attribute, offset, std::nullopt);
}

OAGAttribute OAGGraphCreateOffsetAttribute2(OAGAttribute attribute, long offset, uint64_t size) {
    return create_offset_attribute(attribute, offset, std::optional(size));
}

namespace {
OAGAttribute create_indirect_attribute(OAGAttribute attribute, std::optional<uint64_t> size) {
    return create_offset_attribute(attribute, 0, size, attribute);
}
}

OAGAttribute OAGGraphCreateIndirectAttribute(OAGAttribute attribute) {
    return create_indirect_attribute(attribute, std::nullopt);
}

OAGAttribute OAGGraphCreateIndirectAttribute2(OAGAttribute attribute, uint64_t size) {
    return create_indirect_attribute(attribute, std::optional(size));
}

OAGAttribute OAGGraphCreateIndirectAttribute3(OAGAttribute attribute, uint64_t size) {
    return create_indirect_attribute(attribute, std::optional(size));
}

OAGAttributeFlags OAGGraphGetFlags(OAGAttribute attribute) {
    const OAG::AttributeID id = OAG::AttributeID(attribute);
    id.checkIsDirect();
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    const uint8_t flags = entry != nullptr ? entry->flags : 0;
    unlock_attributes();
    return static_cast<OAGAttributeFlags>(flags);
}

void OAGGraphSetFlags(OAGAttribute attribute, OAGAttributeFlags flags) {
    const OAG::AttributeID id = OAG::AttributeID(attribute);
    id.checkIsDirect();
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    if (entry != nullptr) entry->flags = static_cast<uint8_t>(flags);
    unlock_attributes();
}

namespace {
// Called with attributeLock held.
OAG::AttributeSnapshot snapshot_locked(const StoredAttribute *entry, const OAG::Graph *graph) {
    OAG::AttributeSnapshot snapshot{entry->id, graph};
    const auto *source = entry->parent != OAGAttributeNil ? resolve_locked(entry->id) : entry;
    if (source != nullptr && source->type != nullptr) snapshot.valueType = source->type->name(false).data;
    if (entry->bodyType != nullptr) snapshot.bodyType = entry->bodyType->name(false).data;
    snapshot.dirty = is_stale_locked(entry);
    snapshot.source = entry->parent;
    snapshot.indirect = entry->defaultSource != OAGAttributeNil;
    return snapshot;
}

// Cuts at a character boundary, so that the result stays valid UTF-8.
std::string truncated(const char *text, size_t limit) {
    std::string result = text;
    if (result.size() <= limit) return result;
    while (limit > 0 && (static_cast<unsigned char>(result[limit]) & 0xc0) == 0x80) --limit;
    result.resize(limit);
    return result + "...";
}
}

std::vector<OAG::AttributeSnapshot> OAG::attribute_snapshots(const Graph *graph, size_t valueLimit) {
    std::vector<AttributeSnapshot> result;
    // Copies, as describing a value runs client code.
    std::vector<std::pair<size_t, TakenValue>> values;
    pthread_mutex_lock(&attributeLock);
    std::unordered_map<OAGAttribute, size_t> positions;
    std::vector<const StoredAttribute *> entries;
    for (const auto *entry = attributes; entry != nullptr; entry = entry->next) entries.push_back(entry);
    // The list is newest first.
    std::reverse(entries.begin(), entries.end());
    for (const auto *entry : entries) {
        const auto *resolved = resolve_locked(entry->id);
        if (resolved == nullptr || is_invalidated_locked(entry->id)) continue;
        if (graph != nullptr && resolved->data != graph) continue;
        positions.emplace(entry->id, result.size());
        result.push_back(snapshot_locked(entry, resolved->data));
        if (valueLimit == 0 || !entry->hasValue) continue;
        values.emplace_back(result.size() - 1, copy_value(entry->type, entry->storage));
    }
    // The inputs that a search would follow.
    for (const auto *input : entries) {
        for (const auto *observer = input->observers; observer != nullptr; observer = observer->next) {
            const auto *owner = findAttribute(observer->owner);
            const auto position = positions.find(observer->owner);
            if (owner == nullptr || position == positions.end() || positions.count(input->id) == 0) continue;
            if (!observer->explicitInput && !owner->updating && observer->known.update != owner->update) continue;
            auto &inputs = result[position->second].inputs;
            if (std::find(inputs.begin(), inputs.end(), input->id) == inputs.end()) inputs.push_back(input->id);
        }
    }
    unlock_attributes();
    // Without values there may be no graph yet, and with that no update to hide.
    if (values.empty()) return result;
    const void *update = OAGGraphClearUpdate();
    for (auto &[position, value] : values) {
        char *text = OAGSwiftCopyValueDescription(value.type, value.buffer);
        result[position].value = truncated(text, valueLimit);
        free(text);
        value.destroy();
    }
    OAGGraphSetUpdate(update);
    return result;
}

const OAG::Graph *OAG::attribute_graph(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    const auto *entry = resolve_locked(attribute);
    const Graph *graph = entry != nullptr ? entry->data : nullptr;
    unlock_attributes();
    return graph;
}

std::vector<OAG::AttributeSnapshot> OAG::stack_snapshots() {
    std::vector<AttributeSnapshot> result;
    pthread_mutex_lock(&attributeLock);
    for (const auto *entry = findAttribute(runningRule); entry != nullptr && entry->updating;
         entry = findAttribute(entry->reader)) {
        AttributeSnapshot frame = snapshot_locked(entry, entry->data);
        frame.bodyMetadata = entry->bodyType;
        // All it ever read, as it may not have read them yet this time, inputs in the order of their creation.
        auto inputs = entry->inputs;
        std::reverse(inputs.begin(), inputs.end());
        std::stable_sort(inputs.begin(), inputs.end(),
                         [](const auto &lhs, const auto &rhs) { return lhs.first->id < rhs.first->id; });
        for (const auto &[input, observer] : inputs) {
            const Seen &seen = observer->known;
            // GUESS: an input that is stale and not evaluated yet counts as unchanged.
            const uint64_t before = seen.update == entry->update ? seen.previousGeneration : seen.generation;
            frame.inputs.push_back(observer->readAs);
            frame.changed.push_back(before != input->generation);
        }
        result.push_back(std::move(frame));
    }
    unlock_attributes();
    return result;
}

// The attributes that subgraph updates, applies and dirty checks work on (see OAGSubgraph.cpp).
std::vector<OAGAttribute> OAGAttributesOfSubgraphs(const std::vector<OAGSubgraphRef> &subgraphs, OAGAttributeFlags flags,
                                                   bool onlyDirty) {
    std::vector<OAGAttribute> result;
    pthread_mutex_lock(&attributeLock);
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
        if (entry->subgraph == nullptr || entry->subgraphInvalid || (entry->flags & flags) == 0) continue;
        if (std::find(subgraphs.begin(), subgraphs.end(), entry->subgraph) == subgraphs.end()) continue;
        if (onlyDirty) {
            const bool isRule = entry->ruleIndex != 0 && entry->body != nullptr;
            if (!isRule || entry->updating || (entry->evaluated && !entry->needsEvaluation)) continue;
        }
        result.push_back(entry->id);
    }
    unlock_attributes();
    // The list is newest first; evaluate in creation order, as inputs are created before the rules that read them.
    std::reverse(result.begin(), result.end());
    return result;
}

// One pass over the attributes, however many subgraphs go.
void OAGAttributesInvalidateSubgraphs(const std::vector<OAGSubgraphRef> &subgraphs) {
    if (subgraphs.empty()) return;
    const std::unordered_set<OAGSubgraphRef> doomed(subgraphs.begin(), subgraphs.end());
    pthread_mutex_lock(&attributeLock);
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
        if (doomed.count(entry->ownerSubgraph) == 0) continue;
        entry->subgraphInvalid = true;
        destructionPending = true;
    }
    unlock_attributes();
}

void OAGGraphAddInput(OAGAttribute attribute1, OAGAttribute attribute2, OAGInputOptions options, long token) {
    const OAG::AttributeID id = OAG::AttributeID(attribute1);
    id.checkIsDirect();
    // The rule depends on the input even if it never reads it (an explicit input is a signal): a change of the
    // input makes the rule stale like a read dependency does.
    pthread_mutex_lock(&attributeLock);
    if (auto *owner = findAttribute(attribute1); owner != nullptr) add_input_locked(attribute2, owner, attribute2, nullptr);
    unlock_attributes();
}

namespace {
// Called with attributeLock held. The attributes that a search from `start` visits, breadth first. Offset and indirect
// attributes stand for their source. The inputs of a rule are those it read in its latest evaluation and those added
// with OAGGraphAddInput.
std::vector<StoredAttribute *> search_order_locked(OAGAttribute start, OAGSearchOptions options) {
    std::vector<StoredAttribute *> entries;
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) entries.push_back(entry);
    // The list is newest first; visit neighbors in creation order.
    std::reverse(entries.begin(), entries.end());
    const auto resolve = [](OAGAttribute id) -> StoredAttribute * {
        for (auto *entry = findAttribute(id); entry != nullptr; entry = findAttribute(entry->parent)) {
            if (entry->subgraphInvalid) return nullptr;
            if (entry->parent == OAGAttributeNil) return entry;
        }
        return nullptr;
    };
    std::vector<StoredAttribute *> order;
    StoredAttribute *first = resolve(start);
    if (first == nullptr) return order;
    std::unordered_map<StoredAttribute *, std::vector<StoredAttribute *>> neighbors;
    for (auto *entry : entries) {
        StoredAttribute *input = entry->observers != nullptr ? resolve(entry->id) : nullptr;
        if (input == nullptr) continue;
        for (auto *observer = entry->observers; observer != nullptr; observer = observer->next) {
            StoredAttribute *owner = resolve(observer->owner);
            if (owner == nullptr || !(observer->explicitInput || owner->updating || observer->known.update == owner->update)) {
                continue;
            }
            if (options & OAGSearchOptionsSearchInputs) neighbors[owner].push_back(input);
            if (options & OAGSearchOptionsSearchOutputs) neighbors[input].push_back(owner);
        }
    }
    std::unordered_set<StoredAttribute *> seen{first};
    order.push_back(first);
    for (size_t position = 0; position < order.size(); ++position) {
        for (StoredAttribute *next : neighbors[order[position]]) {
            // GUESS: an attribute without a graph (made outside any subgraph, or its graph released) is always followed.
            const bool otherGraph = next->graph != nullptr && first->graph != nullptr && next->graph != first->graph;
            if (otherGraph && !(options & OAGSearchOptionsTraverseGraphContexts)) continue;
            if (seen.insert(next).second) order.push_back(next);
        }
    }
    return order;
}
}

// The attributes and their order are fixed before the first call of the predicate, which may use the graph. Those it
// destroys are skipped.
bool OAGGraphSearch(OAGAttribute attribute,
                    OAGSearchOptions options,
                    const bool (*predicate)(const void * _Nullable context OAG_SWIFT_CONTEXT, OAGAttribute attribute) OAG_SWIFT_CC(swift),
                    const void * _Nullable context) {
    OAG::ClosureFunction<bool, OAGAttribute> body(predicate, context);
    // Keeps the entries of destroyed attributes until the search is over.
    const OAG::AttributeUse use;
    pthread_mutex_lock(&attributeLock);
    const auto order = search_order_locked(attribute, options);
    unlock_attributes();
    for (StoredAttribute *entry : order) {
        pthread_mutex_lock(&attributeLock);
        const bool destroyed = entry->subgraphInvalid;
        const OAGAttribute id = entry->id;
        unlock_attributes();
        if (!destroyed && body(id)) return true;
    }
    return false;
}

const OAGAttributeInfo OAGGraphGetAttributeInfo(OAGAttribute attribute) {
    const OAG::AttributeID id = OAG::AttributeID(attribute);
    id.checkIsDirect();
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    if (entry == nullptr) {
        unlock_attributes();
        return { nullptr, nullptr };
    }
    if (entry->typeInfo == nullptr) {
        // The body type is the rule's; an attribute that has no rule is its own body (the value it stores).
        auto *info = static_cast<OAGAttributeType *>(calloc(1, sizeof(OAGAttributeType)));
        info->self_id = reinterpret_cast<OAGTypeID>(entry->bodyType != nullptr ? entry->bodyType : entry->type);
        info->value_id = reinterpret_cast<OAGTypeID>(entry->type);
        info->vtable = &OAGAttributeNullVTable;
        entry->typeInfo = info;
    }
    const OAGAttributeInfo info = { entry->typeInfo, entry->body != nullptr ? entry->body : entry->storage };
    unlock_attributes();
    return info;
}

void OAGGraphMutateAttribute(OAGAttribute attribute,
                            const OAGTypeID type,
                            bool invalidating,
                            const void (*function)(const void * _Nullable context OAG_SWIFT_CONTEXT, void *body) OAG_SWIFT_CC(swift),
                            const void * _Nullable context) {
    const OAG::AttributeUse use;
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    if (entry == nullptr || entry->body == nullptr ||
        reinterpret_cast<OAGTypeID>(entry->bodyType) != type) {
        unlock_attributes();
        return;
    }
    // The callback may access other attributes, so release the registry lock.
    const OAG::Graph *data = entry->data;
    unlock_attributes();
    OAG::trace::emit(data, &OAGTrace::begin_modify, attribute);
    function(context, entry->body);
    pthread_mutex_lock(&attributeLock);
    entry->bodyModified = true;
    unlock_attributes();
    if (invalidating) {
        pthread_mutex_lock(&attributeLock);
        TakenValue taken = invalidate_value_locked(entry);
        unlock_attributes();
        taken.destroy();
        notify_invalidation(attribute);
    }
    OAG::trace::emit(data, &OAGTrace::end_modify, attribute);
}

OAGAttribute OAGGraphGetIndirectDependency(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    const OAGAttribute dependency = entry != nullptr ? entry->dependency : OAGAttributeNil;
    unlock_attributes();
    return dependency;
}

void OAGGraphSetIndirectDependency(OAGAttribute attribute1, OAGAttribute attribute2) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute1);
    if (entry != nullptr) entry->dependency = attribute2;
    const auto *resolved = resolve_locked(attribute1);
    const OAG::Graph *graph = resolved != nullptr ? resolved->data : nullptr;
    unlock_attributes();
    if (graph != nullptr) OAG::trace::emit(graph, &OAGTrace::set_dependency, attribute1, attribute2);
}

OAGAttribute OAGGraphGetIndirectAttribute(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    const OAGAttribute source = entry != nullptr ? entry->parent : OAGAttributeNil;
    unlock_attributes();
    return source;
}

void OAGGraphSetIndirectAttribute(OAGAttribute attribute1, OAGAttribute attribute2) {
    // The invalidation callback looks the attribute up.
    const OAG::AttributeUse use;
    bool changed = false;
    const OAG::Graph *traced = nullptr;
    OAGAttribute changedTo = OAGAttributeNil;
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute1);
    if (entry != nullptr && entry->storage == nullptr) {
        // A detached indirect attribute reads its original source. SwiftUI uses
        // that source for default layout and preference values between children.
        const OAGAttribute source = attribute2 == OAGAttributeNil ? entry->defaultSource : attribute2;
        // A source that reads through the attribute itself would never end.
        if (source != entry->parent && !reads_through_locked(source, attribute1)) {
            set_source_locked(entry, source);
            auto *resolved = resolve_locked(attribute1);
            changed = true;
            traced = resolved != nullptr ? resolved->data : nullptr;
            changedTo = source;
        }
    }
    unlock_attributes();
    if (traced != nullptr) OAG::trace::emit(traced, &OAGTrace::set_source, attribute1, changedTo);
    if (changed) notify_invalidation(attribute1);
}

namespace {
// Swift's address of a value without data, such as Void or a rule without stored properties, is arbitrary and can be
// null. Where the Swift side always passes a value, null therefore stands for such a one.
const void *address_of_value(const void *value, const OAG::swift::metadata *type) {
    if (value != nullptr || type == nullptr || type->getValueWitnesses()->getSize() != 0) return value;
    return reinterpret_cast<const void *>(static_cast<uintptr_t>(type->getValueWitnesses()->getAlignment()));
}

// The mode that External, the body of an attribute set from outside, declares.
bool is_equal_value(const void *lhs, const void *rhs, OAGTypeID type) {
    return OAGCompareValues(lhs, rhs, type, OAGComparisonOptionsComparisonModeEquatableAlways);
}
}

namespace {
OAGAttribute create_attribute(long index, const void *body, const void *value, OAGSubgraphRef subgraph) {
    const bool isRule = (index & 1) != 0;
    auto *type = reinterpret_cast<const OAG::swift::metadata *>(
        isRule ? OAGSwiftRuleValueMetadata(index) : reinterpret_cast<const void *>(index));
    if (type == nullptr) return OAGAttributeNil;
    if (subgraph == nullptr) {
        OAG::precondition_failure("attempting to create attribute with no subgraph: %s", type->name(false).data);
    }
    const auto *witnesses = type->getValueWitnesses();
    const size_t alignment = std::max<size_t>(witnesses->getAlignment(), sizeof(void *));
    const size_t size = std::max<size_t>(witnesses->getStride(), 1);
    void *storage = nullptr;
    if (posix_memalign(&storage, alignment, size) != 0) {
        OAG::precondition_failure("attribute allocation failure");
    }
    if (value != nullptr) {
        type->vw_initializeWithCopy(reinterpret_cast<swift::OpaqueValue *>(storage),
                                    reinterpret_cast<swift::OpaqueValue *>(const_cast<void *>(value)));
    }
    void *bodyStorage = nullptr;
    const OAG::swift::metadata *bodyType = nullptr;
    if (isRule) {
        bodyType = reinterpret_cast<const OAG::swift::metadata *>(OAGSwiftRuleBodyMetadata(index));
        body = address_of_value(body, bodyType);
    }
    if (body != nullptr && bodyType != nullptr) {
        const auto *bodyWitnesses = bodyType->getValueWitnesses();
        const size_t bodyAlignment = std::max<size_t>(bodyWitnesses->getAlignment(), sizeof(void *));
        const size_t bodySize = std::max<size_t>(bodyWitnesses->getStride(), 1);
        if (posix_memalign(&bodyStorage, bodyAlignment, bodySize) != 0) {
            OAG::precondition_failure("attribute body allocation failure");
        }
        bodyType->vw_initializeWithCopy(reinterpret_cast<swift::OpaqueValue *>(bodyStorage),
                                         reinterpret_cast<swift::OpaqueValue *>(const_cast<void *>(body)));
    }
    if (isRule) OAGSwiftRetainRuleType(index);
    auto *entry = new StoredAttribute{0, type, storage, value != nullptr, isRule ? index : 0,
                                      bodyStorage, bodyType, false, isRule && bodyStorage != nullptr,
                                      OAGAttributeNil, OAGAttributeNil, 0,
                                      value != nullptr ? 1u : 0u, nullptr, subgraph, nullptr, nullptr};
    entry->external = isRule && (OAGSwiftRuleFlags(index) & OAGAttributeTypeFlagsExternal) != 0;
    // Its value comes from outside: only a read without a value, or an invalidation, runs its body.
    if (entry->external) {
        entry->needsEvaluation = false;
        entry->evaluated = true;
    }
    pthread_mutex_lock(&attributeLock);
    // Under the lock: a release of the graph marks the subgraph first, or finds the attribute afterwards.
    entry->graph = OAGSubgraphFindGraph(subgraph, &entry->data);
    // Without a graph it is like one whose graph was released after it was made.
    entry->graphDestroyed = entry->graph == nullptr;
    if (entry->data != nullptr) {
        ++entry->data->nodes;
        ++entry->data->createdNodes;
    }
    registerAttribute(entry);
    adopt_locked(entry, subgraph);
    const OAGAttribute id = entry->id;
    // Before the unlock, so that a destruction cannot come first.
    OAGTreeAddNode(id);
    const OAG::Graph *data = entry->data;
    unlock_attributes();
    OAG::trace::emit(data, &OAGTrace::added_attribute, id);
    return id;
}
}

void OAGGraphSetIndirectAttribute2(OAGAttribute attribute, OAGAttribute source) {
    OAGGraphSetIndirectAttribute(attribute, source);
}

void OAGGraphResetIndirectAttribute(OAGAttribute attribute) {
    OAGGraphSetIndirectAttribute(attribute, OAGAttributeNil);
}

OAGAttribute OAGGraphCreateAttribute(long index, const void *body, const void * value) {
    return create_attribute(index, body, value, OAGSubgraphGetCurrent());
}

namespace {
// Who a read without another recorder is for: the rule being updated, unless OAGGraphClearUpdate hid it.
OAGAttribute current_reader() {
    return OAG::Graph::updates_are_hidden() ? OAGAttributeNil : updatingAttribute;
}

// Reads `attribute` and records it as the input `readAs` of `recorder`; a nil or destroyed recorder records nothing. A
// weak read of a destroyed attribute gives no value; a strong one is a programming error, unless it may be refused
// (`refuse`, for setting a part and prefetching), which then gives no value either.
OAGValue get_value(OAGAttribute attribute, OAGAttribute readAs, OAGAttribute recorder, OAGValueOptions options,
                   OAGTypeID type, bool weak, bool refuse = false) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    // Identifiers are multiples of four and never reused, so an allocated one that is missing was destroyed.
    // A rule that was destroyed before it produced a value can never produce one, so it reads like a missing one.
    if (entry == nullptr && !weak) {
        if (const auto left = leftValues.find(attribute);
            left != leftValues.end() && left->second.parent == OAGAttributeNil) {
            const auto [leftType, storage] = left->second.value;
            const auto *requested = reinterpret_cast<const OAG::swift::metadata *>(type);
            // Without a type the read only brings the attribute up to date. A type that does not fit falls through to
            // the abort below: a null value would crash the caller later.
            if (requested == nullptr || leftType == requested ||
                requested->getValueWitnesses()->getStride() <= leftType->getValueWitnesses()->getStride()) {
                unlock_attributes();
                return {requested != nullptr ? storage : nullptr, static_cast<OAGChangedValueFlags>(0)};
            }
        }
    }
    const bool destroyed = entry != nullptr ? entry->selfDestroyed && !entry->hasValue
                                            : attribute != 0 && attribute % kAttributeIDStride == 0 &&
                                                  attribute / kAttributeIDStride < attributeTable.size();
    if (!weak && destroyed && find_left_link(attribute) == nullptr) {
        unlock_attributes();
        if (refuse) return {nullptr, static_cast<OAGChangedValueFlags>(0)};
        OAG::precondition_failure("reading destroyed attribute %u", static_cast<uint32_t>(attribute));
    }
    // An indirect attribute with a dependency (OAGGraphSetIndirectDependency, as AnyGesture and AnyView set) is read
    // after the dependency is evaluated: the dependency's rule attaches the child outputs as the attribute's source.
    // Without this the attribute keeps its default source, and an AnyGesture never instantiates its gesture.
    if (entry != nullptr && entry->storage == nullptr && entry->dependency != OAGAttributeNil) {
        const OAGAttribute dependency = entry->dependency;
        auto *dependencyEntry = findAttribute(dependency);
        const OAGTypeID dependencyType = dependencyEntry != nullptr ? reinterpret_cast<OAGTypeID>(dependencyEntry->type) : nullptr;
        // Keeps what the dependency's rule invalidates, which may be what is being read.
        ++attributeUses;
        unlock_attributes();
        get_value(dependency, readAs, recorder, options, dependencyType, true);
        // Before the lookup and the read below: ending it can run code that takes a value away.
        OAGAttributesEndUse(attribute);
        pthread_mutex_lock(&attributeLock);
        entry = findAttribute(attribute);
    }
    OAGAttribute parent = entry != nullptr ? entry->parent : OAGAttributeNil;
    uint64_t offset = entry != nullptr ? entry->offset : 0;
    // A destroyed offset or indirect attribute reads through, without running its dependency. A live source is read, and
    // recorded, like any other.
    if (const auto *link = entry == nullptr && !weak ? find_left_link(attribute) : nullptr) {
        parent = link->parent;
        offset = link->offset;
    }
    if (parent != OAGAttributeNil) {
        auto *parentEntry = findAttribute(parent);
        OAGTypeID parentType = parentEntry != nullptr ? reinterpret_cast<OAGTypeID>(parentEntry->type) : nullptr;
        if (const auto left = leftValues.find(parent); left != leftValues.end()) {
            parentType = reinterpret_cast<OAGTypeID>(left->second.value.type);
        }
        unlock_attributes();
        const OAGValue base = get_value(parent, readAs, recorder, options, parentType, weak, refuse);
        // With its source destroyed, no attribute further down records the read.
        pthread_mutex_lock(&attributeLock);
        if (auto *owner = findAttribute(recorder); owner != nullptr) {
            if (auto *holder = findAttribute(attribute); holder != nullptr && record_holder_locked(attribute) == holder) {
                record_input_locked(holder, owner, readAs, owner);
            }
        }
        unlock_attributes();
        return {base.value != nullptr ? static_cast<const char *>(base.value) + offset : nullptr, base.flags};
    }
    bool needsUpdate = entry != nullptr && is_stale_locked(entry);
    while (needsUpdate) {
        // An initial value is not one of an earlier evaluation.
        const bool wasStale = entry->hasValue && entry->evaluated;
        entry->updating = true;
        entry->previousUpdate = entry->update;
        entry->update = ++updateCount;
        entry->reader = runningRule;
        entry->hadValue = entry->hasValue;
        entry->needsEvaluation = false;
        ++attributeUses;
        const uint64_t generation = entry->generation;
        unlock_attributes();
        const OAGAttribute previous = updatingAttribute;
        const OAG::Graph *traced = entry->data;
        // A stack is what one read on this thread evaluates, the rules it reads included.
        if (previous == OAGAttributeNil) OAG::trace::emit(traced, &OAGTrace::begin_update_stack, attribute);
        OAG::trace::emit(traced, &OAGTrace::begin_update_attribute, attribute);
        OAG::trace::emit(traced, &OAGTrace::set_dirty, attribute, false);
        const bool previousWasStale = updatingAttributeWasStale;
        const OAGAttribute previousRule = std::exchange(runningRule, attribute);
        updatingAttribute = attribute;
        updatingAttributeWasStale = wasStale;
        const void *previousSubgraph = updatingSubgraph;
        updatingSubgraph = OAGSubgraphGetCurrent();
        {
            const OAG::Graph::UpdateScope scope(entry->data, entry->graph);
            if (entry->data != nullptr) {
                ++entry->data->updates;
                if (entry->graph != nullptr && OAGSwiftMainThreadHandlerGraph() == entry->graph &&
                    (OAGSwiftRuleFlags(entry->ruleIndex) & OAGAttributeTypeFlagsMainThread) != 0) {
                    ++entry->data->mainThreadUpdates;
                }
            }
            OAGSwiftUpdateRule(entry->ruleIndex, entry->body, attribute);
        }
        updatingAttribute = previous;
        runningRule = previousRule;
        updatingAttributeWasStale = previousWasStale;
        updatingSubgraph = previousSubgraph;
        pthread_mutex_lock(&attributeLock);
        entry->updating = false;
        if (entry->cancelledUpdate == entry->update) {
            entry->needsEvaluation = true;
            if (OAG::trace::active()) pendingEvents.push_back({entry->data, attribute, OAGAttributeNil});
            forget_reads_locked(entry);
            recall_readers_locked(entry);
            // It ran to its end and its readers have what it stored, so its next evaluation is a later one.
            if (!entry->hadValue) entry->evaluated = true;
        } else {
            entry->evaluated = true;
            entry->cancelledUpdate = 0;
            entry->bodyModified = false;
            drop_given_up_inputs(entry);
        }
        const bool changed = entry->generation != generation;
        // Ending the use runs destroy() and deinitializers, which may take the value away: evaluate again then. Not a
        // rule that its own run left stale, as one without output or a cancelled one, and not for an input they
        // changed, which the next read brings in: either could go on for ever.
        const bool leftStale = is_stale_locked(entry);
        unlock_attributes();
        OAG::trace::emit(traced, &OAGTrace::end_update_attribute, attribute, changed);
        if (previous == OAGAttributeNil) OAG::trace::emit(traced, &OAGTrace::end_update_stack, changed);
        OAGAttributesEndUse(attribute);
        pthread_mutex_lock(&attributeLock);
        needsUpdate = !leftStale && !entry->hasValue && is_stale_locked(entry);
    }
    // Attribute.unsafeBitCast intentionally reads a single-field wrapper using the
    // field's metadata (for example ReferenceDateModifier as Date?). Keep the
    // allocation bound even when the metadata identities differ.
    const auto *requestedType = reinterpret_cast<const OAG::swift::metadata *>(type);
    const bool compatibleType = entry != nullptr && entry->hasValue && entry->type != nullptr && requestedType != nullptr &&
        (entry->type == requestedType ||
         requestedType->getValueWitnesses()->getStride() <= entry->type->getValueWitnesses()->getStride());
    const void *value = compatibleType ? entry->storage : nullptr;
    OAGChangedValueFlags flags = static_cast<OAGChangedValueFlags>(0);
    if (entry != nullptr && value == nullptr && recorder != attribute) {
        // Having no value is news to a recorded recorder too.
        if (auto *owner = findAttribute(recorder); owner != nullptr) {
            for (auto *observer = entry->observers; observer != nullptr; observer = observer->next) {
                if (observer->owner != recorder || !(observer->key == read_key(readAs))) continue;
                observer->handed = owner->update;
                if (owner->updating || recorder == updatingAttribute) observer->readItself = owner->update;
            }
        }
    } else if (value != nullptr && recorder != attribute) {
        if (auto *owner = findAttribute(recorder); owner != nullptr) {
            // A recorder that is not running and was handed what a cancelled rule left behind would not ask it again.
            if (entry->cancelledUpdate != 0 && !owner->updating && recorder != updatingAttribute) {
                mark_stale_locked(owner);
                invalidateObservers(owner);
            }
            auto *observer = findOrAddObserver(entry, owner, readAs);
            observer->handed = owner->update;
            // A recorder that is not running has not seen the value: its next evaluation must still find it changed.
            // One running on another thread counts as running here.
            if (owner->updating || recorder == updatingAttribute) {
                observer->readItself = owner->update;
                observer->known.observe(entry->generation, owner->update);
                if (observer->read.observe(entry->generation, owner->update)) flags = OAGChangedValueFlagsChanged;
            } else if (observer->read.generation != entry->generation) {
                flags = OAGChangedValueFlagsChanged;
            }
        }
    }
    unlock_attributes();
    return OAGValue { value, flags };
}
}

OAGValue OAGAttributeReadValue(OAGAttribute attribute, OAGValueOptions options, OAGTypeID type, bool weak) {
    return get_value(attribute, attribute, current_reader(), options, type, weak);
}

const OAGValue OAGGraphGetValue(OAGAttribute attribute, OAGValueOptions options, OAGTypeID type) {
    return OAGAttributeReadValue(attribute, options, type, false);
}

bool OAGGraphSetValue(OAGAttribute attribute, const void *value, OAGTypeID type) {
    // Assigning runs deinitializers, which must not destroy what is being written.
    const OAG::AttributeUse use;
    value = address_of_value(value, reinterpret_cast<const OAG::swift::metadata *>(type));
    if (value == nullptr) return false;
    pthread_mutex_lock(&attributeLock);
    const bool isPart = parent_of_locked(attribute).first != OAGAttributeNil;
    if (isPart) {
        // Evaluates the source, which has to have a value for a part of it to be set. Setting is not reading: a rule
        // that sets a part does not depend on it. The read goes through destroyed offsets as a strong one does, and is
        // refused where that one would abort, as a dependency may attach such a source only now.
        unlock_attributes();
        if (get_value(attribute, attribute, OAGAttributeNil, 0, type, false, true).value == nullptr) return false;
        pthread_mutex_lock(&attributeLock);
    }
    ValuePlace place = find_value_place(attribute);
    auto *owner = place.owner;
    if (owner == nullptr || (isPart ? !owner->hasValue : reinterpret_cast<OAGTypeID>(owner->type) != type)) {
        unlock_attributes();
        return false;
    }
    const OAG::Graph *data = owner->data;
    // Not an assignment from elsewhere, which marks every observer.
    const bool stored = !isPart && owner->updating && updatingAttribute == attribute;
    // A cancelled rule leaves its old value in place.
    if (stored && owner->cancelledUpdate == owner->update && owner->hadValue && owner->hasValue) {
        unlock_attributes();
        return false;
    }
    if (owner->hasValue && value == place.address) {
        count_change_locked(owner);
        invalidateObservers(owner, stored);
        unlock_attributes();
        OAG::trace::emit(data, &OAGTrace::set_value, attribute);
        return true;
    }
    auto *metadata = reinterpret_cast<const OAG::swift::metadata *>(type);
    // The output of a running rule always counts as a change.
    if (owner->hasValue && !owner->updating) {
        // An == can use the graph, also to change this attribute: compare a copy without the lock.
        TakenValue current = copy_value(metadata, place.address);
        const uint64_t generation = owner->generation;
        unlock_attributes();
        const bool isEqual = is_equal_value(current.buffer, value, type);
        current.destroy();
        pthread_mutex_lock(&attributeLock);
        place = find_value_place(attribute);
        // The value can be gone, or the attribute can have another source now.
        if (place.owner != owner || (isPart && !owner->hasValue)) {
            unlock_attributes();
            return false;
        }
        if (isEqual && owner->hasValue && owner->generation == generation) {
            keep_set_value(owner);
            unlock_attributes();
            return false;
        }
    }
    // Assigning is taking the old value out, copying the new one in and destroying the old one after the unlock.
    TakenValue replaced;
    if (owner->hasValue) replaced = take_value(metadata, place.address);
    metadata->vw_initializeWithCopy(reinterpret_cast<swift::OpaqueValue *>(place.address),
                                    reinterpret_cast<swift::OpaqueValue *>(const_cast<void *>(value)));
    owner->hasValue = true;
    keep_set_value(owner);
    count_change_locked(owner);
    invalidateObservers(owner, stored);
    unlock_attributes();
    OAG::trace::emit(data, &OAGTrace::set_value, attribute);
    replaced.destroy();
    // No invalidation callback here: setting an input only dirties the rules that read it. The callback asks the host
    // for a new transaction, and GraphHost itself sets its transaction and transactionSeed attributes at the start of
    // every transaction, so notifying from here made each transaction schedule the next one forever (100% CPU).
    // Hosts that need an update after setValue call graphDidChange themselves (ViewGraph.setSize etc.);
    // invalidateValue and mutateAttribute(invalidating:) still notify.
    return true;
}

const OAGValue OAGGraphGetInputValue(OAGAttribute attribute, OAGAttribute inputAttribute, OAGValueOptions options, const OAGTypeID type) {
    return get_value(inputAttribute, inputAttribute, attribute, options, type, false);
}

// GUESS: the signature and meaning. The rule depends on the attribute, brought up to date, without reading its value.
void OAGGraphRegisterDependency(OAGAttribute attribute) {
    const OAGAttribute reader = current_reader();
    if (reader == OAGAttributeNil || reader == attribute) return;
    const OAG::AttributeUse use;
    OAGGraphUpdateValue(attribute);
    pthread_mutex_lock(&attributeLock);
    if (auto *owner = findAttribute(reader)) add_input_locked(attribute, owner, attribute, owner);
    unlock_attributes();
}

const void * _Nullable OAGGraphGetOutputValue(OAGTypeID type) {
    // The output of the rule being evaluated: its value from the previous evaluation, if it has one.
    if (updatingAttribute == OAGAttributeNil) return nullptr;
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(updatingAttribute);
    const void *value = entry != nullptr && entry->hasValue && reinterpret_cast<OAGTypeID>(entry->type) == type
        ? entry->storage : nullptr;
    unlock_attributes();
    return value;
}

void OAGGraphSetOutputValue(const void *value, const OAGTypeID type) {
    if (updatingAttribute != OAGAttributeNil) {
        OAGGraphSetValue(updatingAttribute, value, type);
    }
}

// The other states (pending, main references) describe parts of an update that this graph does not have.
static OAGValueState value_state_locked(OAGAttribute attribute) {
    StoredAttribute *entry = nullptr;
    OAGValueState state = OAGValueStateNone;
    // Like a read: an offset or indirect attribute has the value of its source, after its dependency has run.
    OAGAttribute source = attribute;
    for (;; source = parent_of_locked(source).first) {
        entry = findAttribute(source);
        if (entry != nullptr && entry->storage == nullptr && entry->dependency != OAGAttributeNil) {
            const OAGValueState dependency = value_state_locked(entry->dependency);
            if (dependency & OAGValueStateDirty) state |= dependency & (OAGValueStateDirty | OAGValueStateMainThread);
        }
        if (parent_of_locked(source).first == OAGAttributeNil) break;
    }
    // A value kept at the end of a chain, not one asked for by its own id.
    if (entry == nullptr && source != attribute && leftValues.count(source) != 0) state |= OAGValueStateValueExists;
    if (entry != nullptr) {
        if (is_stale_locked(entry)) state |= OAGValueStateDirty;
        if (entry->updating) state |= OAGValueStateUpdating;
        if (entry->hasValue) state |= OAGValueStateValueExists;
        if (entry->bodyModified) state |= OAGValueStateSelfModified;
        if (entry->ruleIndex != 0 && (OAGSwiftRuleFlags(entry->ruleIndex) & OAGAttributeTypeFlagsMainThread) != 0) {
            state |= OAGValueStateMainThread;
        }
    }
    return state;
}

OAGValueState OAGGraphGetValueState(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    const OAGValueState state = value_state_locked(attribute);
    unlock_attributes();
    return state;
}

bool OAGGraphHasValue(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    const OAGAttribute source = find_source_locked(attribute).first;
    const auto *entry = findAttribute(source);
    // A kept value counts for what reads through to it; a destroyed attribute itself has none.
    const bool hasValue = entry != nullptr ? entry->hasValue : source != attribute && leftValues.count(source) != 0;
    unlock_attributes();
    return hasValue;
}

void OAGGraphUpdateValue(OAGAttribute attribute) {
    // A read that records no input and hands no value out.
    get_value(attribute, attribute, OAGAttributeNil, 0, nullptr, false);
}

// GUESS: nothing here can fetch a value in the background, so it is computed at once.
void OAGGraphPrefetchValue(OAGAttribute attribute) {
    // A prefetch asks for nothing: what cannot be read is left alone.
    get_value(attribute, attribute, OAGAttributeNil, 0, nullptr, false, true);
}

void OAGGraphInvalidateValue(OAGAttribute attribute) {
    // The invalidation callback looks the attribute up, so it has to outlive the old value's deinitializer.
    const OAG::AttributeUse use;
    pthread_mutex_lock(&attributeLock);
    // An offset or indirect attribute has no value of its own.
    auto *entry = resolve_locked(attribute);
    if (entry == nullptr) {
        unlock_attributes();
        return;
    }
    const OAGAttribute invalidated = entry->id;
    const OAG::Graph *data = entry->data;
    if (OAG::trace::active()) {
        // Before anything it causes. The use keeps the entry.
        unlock_attributes();
        OAG::trace::emit_graph(data, &OAGTrace::begin_invalidation, invalidated);
        pthread_mutex_lock(&attributeLock);
    }
    TakenValue taken = invalidate_value_locked(entry);
    unlock_attributes();
    taken.destroy();
    notify_invalidation(invalidated);
    OAG::trace::emit_graph(data, &OAGTrace::end_invalidation, invalidated);
}

// GUESS: every rule of the graph gives up its value, as with OAGGraphInvalidateValue, but the host, which asked for
// it, is not called back. Values set from outside stay: nothing could produce them again.
const void OAG::Graph::value_mark_all() const OAG_NOEXCEPT {
    const OAG::AttributeUse use;
    std::vector<TakenValue> taken;
    pthread_mutex_lock(&attributeLock);
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
        if (entry->data != this || entry->subgraphInvalid || entry->updating) continue;
        if (entry->ruleIndex != 0 && !entry->external) taken.push_back(invalidate_value_locked(entry));
    }
    unlock_attributes();
    for (auto &value : taken) value.destroy();
}

void OAGGraphVerifyType(OAGAttribute attribute, OAGTypeID type) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    // An indirect attribute has the type of its source.
    while (entry != nullptr && entry->defaultSource != OAGAttributeNil) entry = findAttribute(entry->parent);
    // GUESS: an offset attribute records no type, so it passes with any.
    const bool matches = entry != nullptr &&
        (entry->parent != OAGAttributeNil || reinterpret_cast<OAGTypeID>(entry->type) == type);
    unlock_attributes();
    if (!matches) OAG::precondition_failure("attribute %u has another type", static_cast<uint32_t>(attribute));
}

OAGGraphRef OAGGraphGetAttributeGraph(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    // Offset and indirect attributes have none of their own.
    const OAGAttribute source = find_source_locked(attribute).first;
    OAGGraphRef graph = nullptr;
    if (const auto *entry = findAttribute(source)) {
        graph = entry->graph;
    } else if (const auto left = leftValues.find(source); left != leftValues.end()) {
        graph = left->second.graph;
    }
    unlock_attributes();
    return graph;
}

OAGSubgraphRef OAGGraphGetAttributeSubgraph(OAGAttribute attribute) {
    OAGSubgraphRef subgraph = OAGGraphGetAttributeSubgraph2(attribute);
    if (subgraph == nullptr) {
        OAG::precondition_failure("no subgraph");
    }
    return subgraph;
}

_Nullable OAGSubgraphRef OAGGraphGetAttributeSubgraph2(OAGAttribute attribute) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(attribute);
    const OAGSubgraphRef subgraph = entry != nullptr ? entry->subgraph : nullptr;
    const OAGAttribute parent = entry != nullptr ? entry->parent : OAGAttributeNil;
    unlock_attributes();
    return subgraph != nullptr || parent == OAGAttributeNil ? subgraph : OAGGraphGetAttributeSubgraph2(parent);
}

namespace {
// Reads of equal bodies share one attribute in the owner's subgraph. Without one it is the current one, or else
// that of the rule being updated.
OAGSubgraphRef cache_subgraph(OAGAttribute owner) {
    OAGSubgraphRef subgraph = owner != OAGAttributeNil ? OAGGraphGetAttributeSubgraph2(owner) : nullptr;
    if (subgraph == nullptr) subgraph = OAGSubgraphGetCurrent();
    return subgraph != nullptr ? subgraph : OAGGraphGetAttributeSubgraph2(updatingAttribute);
}

// Called inside an AttributeUse, which keeps the bodies while they are compared without the lock.
OAGAttribute find_cached_attribute(long hash, OAGTypeID bodyType, const void *body, OAGTypeID valueType,
                                   OAGSubgraphRef subgraph) {
    std::vector<std::pair<OAGAttribute, const void *>> candidates;
    pthread_mutex_lock(&attributeLock);
    for (auto *entry = attributes; entry != nullptr; entry = entry->next) {
        if (!entry->cached || entry->subgraphInvalid || entry->subgraph != subgraph || entry->cacheHash != hash ||
            reinterpret_cast<OAGTypeID>(entry->bodyType) != bodyType ||
            reinterpret_cast<OAGTypeID>(entry->type) != valueType) {
            continue;
        }
        candidates.emplace_back(entry->id, entry->body);
    }
    unlock_attributes();
    for (const auto &[id, other] : candidates) {
        if (OAGCompareValues(other, body, bodyType, OAGComparisonOptionsComparisonModeEquatableAlways)) return id;
    }
    return OAGAttributeNil;
}

// The input is the owner's, or without one the current reader's.
OAGValue read_cached_attribute(OAGAttribute attribute, OAGAttribute owner, OAGTypeID valueType) {
    const OAGAttribute recorder = owner != OAGAttributeNil ? owner : current_reader();
    return get_value(attribute, attribute, recorder, 0, valueType, false);
}
}

// GUESS: the options change nothing, and the flags are those of a read of the cached attribute.
const void * OAGGraphReadCachedAttribute(long hashValue, OAGTypeID bodyType, const void *bodyPointer, OAGTypeID valueType, OAGCachedValueOptions options, OAGAttribute attribute,
    OAGChangedValueFlags *changedValueFlags,
    long (*makeIndex)(const void *context OAG_SWIFT_CONTEXT, OAGGraphContextRef _Nullable graphContext) OAG_SWIFT_CC(swift),
    const void *context) {
    OAGAttributesBeginUse();
    const OAGSubgraphRef subgraph = cache_subgraph(attribute);
    OAGAttribute cached = find_cached_attribute(hashValue, bodyType, bodyPointer, valueType, subgraph);
    if (cached == OAGAttributeNil) {
        // Nothing would ever free it.
        if (subgraph == nullptr) OAG::precondition_failure("no subgraph for a cached attribute");
        OAG::Graph *data;
        const OAGGraphRef graph = OAGSubgraphFindGraph(subgraph, &data);
        const long index = makeIndex(context, graph != nullptr ? OAGGraphGetGraphContext(graph) : nullptr);
        // The subgraph chosen here owns it, not the rule that happens to read first.
        const void *previousSubgraph = std::exchange(updatingSubgraph, nullptr);
        cached = create_attribute(index, bodyPointer, nullptr, subgraph);
        updatingSubgraph = previousSubgraph;
        OAGSwiftReleaseRuleType(index);
        pthread_mutex_lock(&attributeLock);
        if (auto *entry = findAttribute(cached); entry != nullptr) {
            entry->cached = true;
            entry->cacheHash = hashValue;
        }
        unlock_attributes();
    }
    const OAGValue result = read_cached_attribute(cached, attribute, valueType);
    *changedValueFlags = result.flags;
    // Its value is handed out, so it outlives this use even if its subgraph is gone.
    OAGAttributesEndUse(cached);
    return result.value;
}

const void * _Nullable OAGGraphReadCachedAttributeIfExists(long hashValue, OAGTypeID bodyType, const void *bodyPointer, OAGTypeID valueType, OAGCachedValueOptions options, OAGAttribute attribute,
    OAGChangedValueFlags *changedValueFlags) {
    OAGAttributesBeginUse();
    const OAGAttribute cached =
        find_cached_attribute(hashValue, bodyType, bodyPointer, valueType, cache_subgraph(attribute));
    const OAGValue result = cached != OAGAttributeNil ? read_cached_attribute(cached, attribute, valueType)
                                                      : OAGValue { nullptr, static_cast<OAGChangedValueFlags>(0) };
    *changedValueFlags = result.flags;
    OAGAttributesEndUse(cached);
    return result.value;
}

void OAGGraphCancelUpdate(void) {
    cancel_update(false);
}

bool OAGGraphCancelUpdateIfNeeded(void) {
    return cancel_update(true);
}

bool OAGGraphUpdateWasCancelled(void) {
    pthread_mutex_lock(&attributeLock);
    auto *entry = findAttribute(updatingAttribute);
    const bool cancelled = entry != nullptr && entry->hadValue && entry->cancelledUpdate != 0;
    unlock_attributes();
    return cancelled;
}

void OAGGraphWithUpdate(
    OAGAttribute attribute,
    void (* callback)(const void *context OAG_SWIFT_CONTEXT) OAG_SWIFT_CC(swift),
    const void *context
) {
    const OAG::AttributeUse use;
    const OAGAttribute previous = updatingAttribute;
    const bool previousWasStale = updatingAttributeWasStale;
    const void *previousSubgraph = updatingSubgraph;
    // What the callback reads and outputs is the attribute's, as in its rule.
    if (attribute != previous) updatingAttributeWasStale = false;
    updatingAttribute = attribute;
    updatingSubgraph = OAGSubgraphGetCurrent();
    pthread_mutex_lock(&attributeLock);
    auto *entry = resolve_locked(attribute);
    OAG::Graph *data = entry != nullptr ? entry->data : nullptr;
    const OAGGraphRef graph = entry != nullptr ? entry->graph : nullptr;
    unlock_attributes();
    {
        const OAG::Graph::UpdateScope scope(data, graph);
        callback(context);
    }
    updatingAttribute = previous;
    updatingAttributeWasStale = previousWasStale;
    updatingSubgraph = previousSubgraph;
}

namespace {
// Called with attributeLock held. The inputs of `owner` that OAGGraphAnyInputsChanged asks about.
std::vector<std::pair<StoredAttribute *, ObservedGeneration *>> inputs_locked(const StoredAttribute *owner,
                                                                              const OAGAttribute *excluded_inputs,
                                                                              size_t count) {
    std::vector<ReadKey> excluded;
    for (size_t index = 0; index < count; ++index) excluded.push_back(read_key(excluded_inputs[index]));
    std::vector<std::pair<StoredAttribute *, ObservedGeneration *>> inputs;
    for (const auto &[entry, observer] : owner->inputs) {
        // A rule whose indirect input leads back to it has a record of itself, which a later source moves on. It is no
        // change to ask about: every value the rule sets would be one.
        if (entry == owner || entry->subgraphInvalid) continue;
        if (std::find(excluded.begin(), excluded.end(), observer->key) != excluded.end()) continue;
        inputs.emplace_back(entry, observer);
    }
    return inputs;
}
}

// The inputs are those the rule read and those of OAGGraphAddInput: a rule whose inputs did not change may skip its
// reads, and still has to hear of the next change. drop_given_up_inputs has the exception.
bool OAGGraphAnyInputsChanged(const OAGAttribute *excluded_inputs, size_t count) {
    // Keeps the attributes across the evaluations below.
    const OAG::AttributeUse use;
    const OAGAttribute rule = updatingAttribute;
    std::vector<std::pair<OAGAttribute, OAGTypeID>> stale;
    pthread_mutex_lock(&attributeLock);
    auto *owner = findAttribute(rule);
    if (owner == nullptr) {
        unlock_attributes();
        return false;
    }
    for (const auto &[entry, observer] : inputs_locked(owner, excluded_inputs, count)) {
        stale.emplace_back(entry->id, reinterpret_cast<OAGTypeID>(entry->type));
    }
    unlock_attributes();
    // A stale input is brought up to date first, without counting as read. That may invalidate other inputs, and may
    // move records to another source, so they are collected again afterwards.
    for (const auto &[id, type] : stale) {
        get_value(id, id, OAGAttributeNil, 0, type, true);
    }
    bool changed = false;
    pthread_mutex_lock(&attributeLock);
    // The use keeps `owner`.
    for (const auto &[entry, observer] : inputs_locked(owner, excluded_inputs, count)) {
        if (observer->known.observe(entry->generation, owner->update)) {
            observer->heard = owner->update;
            changed = true;
        }
    }
    unlock_attributes();
    return changed;
}
