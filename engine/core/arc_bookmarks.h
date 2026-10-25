#ifndef ARC_CORE_ARC_BOOKMARKS_H_
#define ARC_CORE_ARC_BOOKMARKS_H_

#import "arc/api/ArcCore.h"

namespace bookmarks {
class BookmarkModel;
class BookmarkNode;
}  // namespace bookmarks

namespace arc {

// Wraps `node`. When `node` belongs to the BookmarkModel of a loaded profile,
// the wrapper is live: its properties and `liveChildren` read the model on
// every access and `isValid` turns NO once the node is removed. Otherwise
// (for example a node of a temporary model) the whole subtree is copied and
// `isValid` stays YES. Returns nil for a null node.
ArcBookmarkTreeNode* BookmarkTreeNodeFromNode(
    const bookmarks::BookmarkNode* node);

// The node of `model` that `treeNode` stands for, or null if it was removed or
// belongs to another model.
const bookmarks::BookmarkNode* BookmarkNodeFromTreeNode(
    ArcBookmarkTreeNode* treeNode,
    bookmarks::BookmarkModel* model);

}  // namespace arc

#endif  // ARC_CORE_ARC_BOOKMARKS_H_
