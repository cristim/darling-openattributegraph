//
//  Graph.cpp
//  OpenAttributeGraphCxx

#include <OpenAttributeGraphCxx/Graph/Graph.hpp>
#include <OpenAttributeGraphCxx/Graph/Subgraph.hpp>
#include <OpenAttributeGraph/OAGGraphDescription.h>
#include <dispatch/dispatch.h>
#include <pthread.h>

pthread_key_t OAG::Graph::_current_update_key;

// Both keys, on first use: an update or a lookup of the current subgraph can come before the first graph, and a key
// that was not created is key 0, which belongs to someone else.
void OAG::Graph::make_keys() OAG_NOEXCEPT {
    // libdispatch is not supported on WASI
    // Tracked via https://github.com/swiftwasm/swift/issues/5565
    #if !OAG_TARGET_OS_WASI
    static dispatch_once_t make_keys;
    dispatch_once_f(&make_keys, nullptr, [](void * _Nullable context){
        pthread_key_create(&_current_update_key, nullptr);
        OAG::Subgraph::make_current_subgraph_key();
    });
    #endif
}

OAG::Graph::Graph() OAG_NOEXCEPT {
    make_keys();
    // TODO
}

OAG::Graph::UpdateScope::UpdateScope() OAG_NOEXCEPT : _previous(pthread_getspecific(current_key())) {
    pthread_setspecific(current_key(), this);
}

OAG::Graph::UpdateScope::~UpdateScope() OAG_NOEXCEPT {
    pthread_setspecific(current_key(), _previous);
}

bool OAG::Graph::updates_are_hidden() OAG_NOEXCEPT {
    return (reinterpret_cast<uintptr_t>(pthread_getspecific(current_key())) & 1) != 0;
}

const void OAG::Graph::value_mark_all() const OAG_NOEXCEPT {
    // TODO
}

void OAG::Graph::all_start_profiling(uint32_t) OAG_NOEXCEPT {
    // TODO
}
void OAG::Graph::all_stop_profiling() OAG_NOEXCEPT {
    // TODO
}
void OAG::Graph::start_profiling(uint32_t) OAG_NOEXCEPT {
    // TODO
}
void OAG::Graph::stop_profiling() OAG_NOEXCEPT {
    // TODO
}

const bool OAG::Graph::thread_is_updating() const OAG_NOEXCEPT {
    void *current = pthread_getspecific(current_key());
    if (!current) {
        return false;
    }
    // TODO
    return false;
}

const bool OAG::Graph::is_context_updating(const OAG::Graph::Context&) const OAG_NOEXCEPT {
    // TODO
    return false;
}
