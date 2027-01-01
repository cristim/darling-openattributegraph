// Copyright (C) 2026 Darling contributors
//
//  find_in_both.hpp
//  Utilities

#ifndef UTILITIES_FIND_IN_BOTH_HPP
#define UTILITIES_FIND_IN_BOTH_HPP

#include <Utilities/Base.hpp>
#include <utility>
#include <vector>

OAG_ASSUME_NONNULL_BEGIN

namespace util {

/// Finds a node that is in a linked list and, with something else, in a vector, or in neither. Walks the two in step,
/// so that the shorter one sets the cost. Returns null if it is not there.
template <typename Node, typename First, typename IsNode, typename IsEntry>
Node *_Nullable find_in_both(Node *_Nullable node, const std::vector<std::pair<First, Node *>> &entries, IsNode is_node,
                             IsEntry is_entry) {
    for (auto entry = entries.begin(); node != nullptr && entry != entries.end(); node = node->next, ++entry) {
        if (is_node(*node)) return node;
        if (is_entry(*entry)) return entry->second;
    }
    return nullptr;
}

} /* namespace util */

OAG_ASSUME_NONNULL_END

#endif /* UTILITIES_FIND_IN_BOTH_HPP */
