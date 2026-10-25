#import "arc/core/arc_bookmarks.h"

#import <objc/message.h>
#import <objc/runtime.h>

#include <cstdint>
#include <memory>
#include <optional>
#include <set>
#include <string>

#import "arc/core/arc_engine.h"
#import "arc/core/arc_internal.h"
#import "arc/core/arc_stub_support.h"
#include "base/location.h"
#include "base/scoped_observation.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/sys_string_conversions.h"
#include "base/time/time.h"
#include "base/uuid.h"
#include "chrome/browser/bookmarks/bookmark_model_factory.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "components/bookmarks/browser/bookmark_client.h"
#include "components/bookmarks/browser/bookmark_model.h"
#include "components/bookmarks/browser/bookmark_model_observer.h"
#include "components/bookmarks/browser/bookmark_node.h"
#include "components/bookmarks/browser/bookmark_utils.h"
#include "components/bookmarks/common/bookmark_metrics.h"
#include "net/base/apple/url_conversions.h"
#include "url/gurl.h"

using bookmarks::BookmarkModel;
using bookmarks::BookmarkNode;

// The app implements none of these (runtime-observations.md 11.6); the
// names mirror Chromium's BookmarkModelObserver.
@protocol EngineBookmarkModelObserver <NSObject>
@optional
- (void)bookmarkModelLoaded;
- (void)bookmarkNodeAddedToParent:(ArcBookmarkTreeNode*)parent
                          atIndex:(NSInteger)index
                      addedByUser:(BOOL)addedByUser;
- (void)bookmarkNodeMovedFromParent:(ArcBookmarkTreeNode*)oldParent
                           oldIndex:(NSInteger)oldIndex
                           toParent:(ArcBookmarkTreeNode*)newParent
                           newIndex:(NSInteger)newIndex;
- (void)bookmarkNodeRemovedFromParent:(ArcBookmarkTreeNode*)parent
                             oldIndex:(NSInteger)oldIndex
                                 node:(ArcBookmarkTreeNode*)node
               noLongerBookmarkedURLs:(NSArray<NSURL*>*)urls;
- (void)bookmarkNodeChanged:(ArcBookmarkTreeNode*)node;
- (void)bookmarkMetaInfoChanged:(ArcBookmarkTreeNode*)node;
- (void)bookmarkNodeFaviconChanged:(ArcBookmarkTreeNode*)node;
- (void)bookmarkNodeChildrenReordered:(ArcBookmarkTreeNode*)node;
- (void)bookmarkAllUserNodesRemoved:(NSArray<NSURL*>*)urls;
@end

@interface ArcBookmarkTreeNode ()
- (instancetype)initArcWithNode:(const BookmarkNode*)node
                        context:(ArcBrowserContext*)context;
- (const BookmarkNode*)arc_nodeInModel:(BookmarkModel*)model;
@end

namespace {

BookmarkModel* LoadedModelForProfile(Profile* profile) {
  BookmarkModel* model =
      profile ? BookmarkModelFactory::GetForBrowserContext(profile) : nullptr;
  return model && model->loaded() ? model : nullptr;
}

BookmarkModel* LoadedModel(ArcBrowserContext* context) {
  return LoadedModelForProfile(context.arc_profile);
}

const BookmarkNode* NodeByUuid(BookmarkModel* model, const base::Uuid& uuid) {
  if (!uuid.is_valid()) {
    return nullptr;
  }
  if (const BookmarkNode* node = model->GetNodeByUuid(
          uuid, BookmarkModel::NodeTypeForUuidLookup::kLocalOrSyncableNodes)) {
    return node;
  }
  return model->GetNodeByUuid(
      uuid, BookmarkModel::NodeTypeForUuidLookup::kAccountNodes);
}

bool UuidInUse(BookmarkModel* model, const base::Uuid& uuid) {
  return NodeByUuid(model, uuid) || uuid == model->root_node()->uuid();
}

GURL URLFromArgument(id value) {
  if ([value isKindOfClass:[NSURL class]]) {
    return net::GURLWithNSURL(value);
  }
  if ([value isKindOfClass:[NSString class]]) {
    return GURL(base::SysNSStringToUTF8(value));
  }
  return GURL();
}

std::u16string TitleFromArgument(id value) {
  return [value isKindOfClass:[NSString class]]
             ? base::SysNSStringToUTF16(value)
             : std::u16string();
}

base::Uuid UuidFromArgument(id value) {
  if ([value isKindOfClass:[NSUUID class]]) {
    return base::Uuid::ParseCaseInsensitive(
        base::SysNSStringToUTF8([value UUIDString]));
  }
  if ([value isKindOfClass:[NSString class]]) {
    return base::Uuid::ParseCaseInsensitive(base::SysNSStringToUTF8(value));
  }
  return base::Uuid();
}

NSDate* DateFromTime(base::Time time) {
  return time.is_null() ? nil : time.ToNSDate();
}

// Nodes are named by an ArcBookmarkTreeNode, a UUID (NSUUID or string), or a
// node id (NSNumber or decimal string); the app passes nodes and NSString
// uuids (runtime-observations.md 11.6).
const BookmarkNode* ResolveNode(BookmarkModel* model, id value) {
  if (!model || !value) {
    return nullptr;
  }
  if ([value isKindOfClass:[ArcBookmarkTreeNode class]]) {
    return arc::BookmarkNodeFromTreeNode(value, model);
  }
  base::Uuid uuid = UuidFromArgument(value);
  if (uuid.is_valid()) {
    return uuid == model->root_node()->uuid() ? model->root_node()
                                               : NodeByUuid(model, uuid);
  }
  int64_t nodeId = 0;
  if ([value isKindOfClass:[NSNumber class]]) {
    nodeId = [value longLongValue];
  } else if (![value isKindOfClass:[NSString class]] ||
             !base::StringToInt64(base::SysNSStringToUTF8(value), &nodeId)) {
    return nullptr;
  }
  return bookmarks::GetBookmarkNodeByID(model, nodeId);
}

// A nil parent stands for the bookmarks bar folder.
const BookmarkNode* ResolveParent(BookmarkModel* model, id value) {
  const BookmarkNode* parent =
      value ? ResolveNode(model, value) : model->bookmark_bar_node();
  if (!parent || !parent->is_folder() || model->is_root_node(parent) ||
      model->client()->IsNodeManaged(parent)) {
    return nullptr;
  }
  return parent;
}

size_t InsertionIndex(const BookmarkNode* parent, NSInteger index) {
  size_t count = parent->children().size();
  return index < 0 || static_cast<size_t>(index) > count
             ? count
             : static_cast<size_t>(index);
}

bool IsEditable(BookmarkModel* model, const BookmarkNode* node) {
  return node && !model->is_permanent_node(node) &&
         !model->client()->IsNodeManaged(node);
}

std::optional<base::Uuid> NewNodeUuid(id value) {
  base::Uuid uuid = UuidFromArgument(value);
  if (!uuid.is_valid()) {
    return std::nullopt;
  }
  return uuid;
}

}  // namespace

@interface EngineBookmarkObservers : NSObject
- (instancetype)initWithContext:(ArcBrowserContext*)context;
- (void)addObserver:(id)observer;
- (void)removeObserver:(id)observer;
- (BOOL)wants:(SEL)selector;
- (ArcBookmarkTreeNode*)nodeFor:(const BookmarkNode*)node;
- (void)deliver:(SEL)selector
           with:(void (^)(id<EngineBookmarkModelObserver> observer))send;
@end

namespace {

NSArray<NSURL*>* URLList(const std::set<GURL>& urls) {
  NSMutableArray<NSURL*>* list = [NSMutableArray array];
  for (const GURL& url : urls) {
    if (NSURL* value = net::NSURLWithGURL(url)) {
      [list addObject:value];
    }
  }
  return list;
}

class BookmarkModelBridge : public bookmarks::BookmarkModelObserver {
 public:
  BookmarkModelBridge(BookmarkModel* model, EngineBookmarkObservers* owner)
      : owner_(owner) {
    observation_.Observe(model);
  }

  void BookmarkModelLoaded(bool ids_reassigned) override {
    [owner_ deliver:@selector(bookmarkModelLoaded)
               with:^(id<EngineBookmarkModelObserver> observer) {
                 [observer bookmarkModelLoaded];
               }];
  }
  void BookmarkModelBeingDeleted() override { observation_.Reset(); }
  void BookmarkNodeMoved(const BookmarkNode* old_parent,
                         size_t old_index,
                         const BookmarkNode* new_parent,
                         size_t new_index) override {
    SEL selector = @selector
        (bookmarkNodeMovedFromParent:oldIndex:toParent:newIndex:);
    if (![owner_ wants:selector]) {
      return;
    }
    ArcBookmarkTreeNode* from = [owner_ nodeFor:old_parent];
    ArcBookmarkTreeNode* to = [owner_ nodeFor:new_parent];
    NSInteger from_index = static_cast<NSInteger>(old_index);
    NSInteger to_index = static_cast<NSInteger>(new_index);
    [owner_ deliver:selector
               with:^(id<EngineBookmarkModelObserver> observer) {
                 [observer bookmarkNodeMovedFromParent:from
                                              oldIndex:from_index
                                              toParent:to
                                              newIndex:to_index];
               }];
  }
  void BookmarkNodeAdded(const BookmarkNode* parent,
                         size_t index,
                         bool added_by_user) override {
    SEL selector = @selector(bookmarkNodeAddedToParent:atIndex:addedByUser:);
    if (![owner_ wants:selector]) {
      return;
    }
    ArcBookmarkTreeNode* folder = [owner_ nodeFor:parent];
    NSInteger position = static_cast<NSInteger>(index);
    BOOL by_user = added_by_user;
    [owner_ deliver:selector
               with:^(id<EngineBookmarkModelObserver> observer) {
                 [observer bookmarkNodeAddedToParent:folder
                                             atIndex:position
                                         addedByUser:by_user];
               }];
  }
  void BookmarkNodeRemoved(const BookmarkNode* parent,
                           size_t old_index,
                           const BookmarkNode* node,
                           const std::set<GURL>& no_longer_bookmarked,
                           const base::Location& location) override {
    SEL selector = @selector
        (bookmarkNodeRemovedFromParent:oldIndex:node:noLongerBookmarkedURLs:);
    if (![owner_ wants:selector]) {
      return;
    }
    ArcBookmarkTreeNode* folder = [owner_ nodeFor:parent];
    ArcBookmarkTreeNode* removed =
        [[ArcBookmarkTreeNode alloc] initArcWithNode:node context:nil];
    NSInteger position = static_cast<NSInteger>(old_index);
    NSArray<NSURL*>* urls = URLList(no_longer_bookmarked);
    [owner_ deliver:selector
               with:^(id<EngineBookmarkModelObserver> observer) {
                 [observer bookmarkNodeRemovedFromParent:folder
                                                oldIndex:position
                                                    node:removed
                                  noLongerBookmarkedURLs:urls];
               }];
  }
  void BookmarkNodeChanged(const BookmarkNode* node) override {
    SendNode(@selector(bookmarkNodeChanged:), node);
  }
  void BookmarkMetaInfoChanged(const BookmarkNode* node) override {
    SendNode(@selector(bookmarkMetaInfoChanged:), node);
  }
  void BookmarkNodeFaviconChanged(const BookmarkNode* node) override {
    SendNode(@selector(bookmarkNodeFaviconChanged:), node);
  }
  void BookmarkNodeChildrenReordered(const BookmarkNode* node) override {
    SendNode(@selector(bookmarkNodeChildrenReordered:), node);
  }
  void BookmarkAllUserNodesRemoved(const std::set<GURL>& removed_urls,
                                   const base::Location& location) override {
    SEL selector = @selector(bookmarkAllUserNodesRemoved:);
    if (![owner_ wants:selector]) {
      return;
    }
    NSArray<NSURL*>* urls = URLList(removed_urls);
    [owner_ deliver:selector
               with:^(id<EngineBookmarkModelObserver> observer) {
                 [observer bookmarkAllUserNodesRemoved:urls];
               }];
  }

 private:
  void SendNode(SEL selector, const BookmarkNode* node) {
    if (![owner_ wants:selector]) {
      return;
    }
    ArcBookmarkTreeNode* value = [owner_ nodeFor:node];
    [owner_ deliver:selector
               with:^(id<EngineBookmarkModelObserver> observer) {
                 ((void (*)(id, SEL, ArcBookmarkTreeNode*))objc_msgSend)(
                     observer, selector, value);
               }];
  }

  __weak EngineBookmarkObservers* owner_;
  base::ScopedObservation<BookmarkModel, bookmarks::BookmarkModelObserver>
      observation_{this};
};

}  // namespace

@implementation EngineBookmarkObservers {
  __weak ArcBrowserContext* _context;
  NSHashTable* _observers;
  std::unique_ptr<BookmarkModelBridge> _bridge;
}

- (instancetype)initWithContext:(ArcBrowserContext*)context {
  if ((self = [super init])) {
    _context = context;
    _observers = [NSHashTable weakObjectsHashTable];
  }
  return self;
}

- (void)addObserver:(id)observer {
  [_observers addObject:observer];
  Profile* profile = _context.arc_profile;
  if (!_bridge && profile) {
    if (BookmarkModel* model =
            BookmarkModelFactory::GetForBrowserContext(profile)) {
      _bridge = std::make_unique<BookmarkModelBridge>(model, self);
    }
  }
}

- (void)removeObserver:(id)observer {
  [_observers removeObject:observer];
}

- (BOOL)wants:(SEL)selector {
  if (arc::IsShuttingDown()) {
    return NO;
  }
  for (id observer in _observers.allObjects) {
    if ([observer respondsToSelector:selector]) {
      return YES;
    }
  }
  return NO;
}

- (ArcBookmarkTreeNode*)nodeFor:(const BookmarkNode*)node {
  return node ? [[ArcBookmarkTreeNode alloc] initArcWithNode:node
                                                     context:_context]
              : nil;
}

- (void)deliver:(SEL)selector
           with:(void (^)(id<EngineBookmarkModelObserver> observer))send {
  if (![self wants:selector]) {
    return;
  }
  __weak EngineBookmarkObservers* weakSelf = self;
  ArcPostToMain(^{
    EngineBookmarkObservers* strongSelf = weakSelf;
    if (!strongSelf || arc::IsShuttingDown()) {
      return;
    }
    for (id observer in strongSelf->_observers.allObjects) {
      if ([observer respondsToSelector:selector]) {
        send(observer);
      }
    }
  });
}

@end

@implementation ArcBookmarkTreeNode {
  NSInteger _nodeType;
  BOOL _isFolder;
  BOOL _isUrl;
  NSString* _nodeID;
  NSString* _uuid;
  NSString* _parentNodeID;
  int _index;
  NSURL* _url;
  NSString* _title;
  NSURL* _faviconUrl;
  NSDate* _dateAdded;
  NSDate* _dateFolderModified;
  BOOL _isValid;
  // Set for nodes of a profile's model; the properties then follow the model.
  __weak ArcBrowserContext* _context;
  BOOL _live;
  BOOL _isRoot;
  int64_t _id;
  NSArray<ArcBookmarkTreeNode*>* _snapshotChildren;
}

- (instancetype)initArcWithNode:(const BookmarkNode*)node
                        context:(ArcBrowserContext*)context {
  if ((self = [super init])) {
    _context = context;
    _live = context != nil;
    _isRoot = !node->parent();
    _id = node->id();
    [self arc_fillFromNode:node];
    if (!_live) {
      NSMutableArray<ArcBookmarkTreeNode*>* children = [NSMutableArray array];
      for (const auto& child : node->children()) {
        [children addObject:[[ArcBookmarkTreeNode alloc]
                                initArcWithNode:child.get()
                                        context:nil]];
      }
      _snapshotChildren = children;
    }
  }
  return self;
}

- (void)arc_fillFromNode:(const BookmarkNode*)node {
  _nodeType = node->type();
  _isFolder = node->is_folder();
  _isUrl = node->is_url();
  _nodeID = base::SysUTF8ToNSString(base::NumberToString(node->id()));
  _uuid = base::SysUTF8ToNSString(node->uuid().AsLowercaseString());
  _parentNodeID =
      node->parent()
          ? base::SysUTF8ToNSString(base::NumberToString(node->parent()->id()))
          : nil;
  std::optional<size_t> index =
      node->parent() ? node->parent()->GetIndexOf(node) : std::nullopt;
  _index = index ? static_cast<int>(*index) : -1;
  _url = node->is_url() ? net::NSURLWithGURL(node->url()) : nil;
  _title = base::SysUTF16ToNSString(node->GetTitle());
  _faviconUrl = node->icon_url() && node->icon_url()->is_valid()
                    ? net::NSURLWithGURL(*node->icon_url())
                    : nil;
  _dateAdded = DateFromTime(node->date_added());
  _dateFolderModified = DateFromTime(node->date_folder_modified());
  _isValid = YES;
}

- (const BookmarkNode*)arc_nodeInModel:(BookmarkModel*)model {
  if (!model) {
    return nullptr;
  }
  if (_isRoot) {
    return model->root_node();
  }
  const BookmarkNode* node = NodeByUuid(
      model, base::Uuid::ParseLowercase(base::SysNSStringToUTF8(_uuid)));
  return node && node->id() == _id ? node : nullptr;
}

// Re-reads the node in live mode; a removed node keeps its last values and
// reports isValid NO.
- (const BookmarkNode*)arc_refresh {
  if (!_live) {
    return nullptr;
  }
  const BookmarkNode* node = [self arc_nodeInModel:LoadedModel(_context)];
  if (node) {
    [self arc_fillFromNode:node];
  } else {
    _isValid = NO;
  }
  return node;
}

- (BookmarkModel*)arc_model {
  return _live ? LoadedModel(_context) : nullptr;
}

- (NSInteger)nodeType {
  [self arc_refresh];
  return _nodeType;
}

- (BOOL)isFolder {
  [self arc_refresh];
  return _isFolder;
}

- (BOOL)isUrl {
  [self arc_refresh];
  return _isUrl;
}

- (NSString*)nodeID {
  return _nodeID;
}

- (NSString*)uuid {
  return _uuid;
}

- (NSString*)parentNodeID {
  [self arc_refresh];
  return _parentNodeID;
}

- (int)index {
  [self arc_refresh];
  return _index;
}

- (NSURL*)url {
  [self arc_refresh];
  return _url;
}

- (NSString*)title {
  [self arc_refresh];
  return _title;
}

- (NSURL*)faviconUrl {
  [self arc_refresh];
  return _faviconUrl;
}

- (NSDate*)dateAdded {
  [self arc_refresh];
  return _dateAdded;
}

- (NSDate*)dateFolderModified {
  [self arc_refresh];
  return _dateFolderModified;
}

- (BOOL)isValid {
  [self arc_refresh];
  return _isValid;
}

- (NSArray*)liveChildren {
  if (!_live) {
    return _snapshotChildren ?: @[];
  }
  const BookmarkNode* node = [self arc_refresh];
  if (!node) {
    return @[];
  }
  ArcBrowserContext* context = _context;
  NSMutableArray<ArcBookmarkTreeNode*>* children = [NSMutableArray array];
  for (const auto& child : node->children()) {
    [children addObject:[[ArcBookmarkTreeNode alloc] initArcWithNode:child.get()
                                                             context:context]];
  }
  return children;
}

- (BOOL)isEqual:(id)other {
  if (self == other) {
    return YES;
  }
  if (![other isKindOfClass:[ArcBookmarkTreeNode class]]) {
    return NO;
  }
  ArcBookmarkTreeNode* node = other;
  return [node.uuid isEqualToString:_uuid] &&
         [node.nodeID isEqualToString:_nodeID];
}

- (NSUInteger)hash {
  return _uuid.hash;
}

- (NSString*)description {
  return [NSString stringWithFormat:@"<ArcBookmarkTreeNode %@ %@ \"%@\">",
                                    _nodeID, _uuid, _title];
}

#include "arc/gen/stubs/ArcBookmarkTreeNode.inc"

@end

@implementation ArcBookmarkImportTargets

- (id)initWithBookmarkBarBookmarksTargetNode:(id)bookmarkBarBookmarksTargetNode
                withOtherBookmarksTargetNode:(id)otherBookmarksTargetNode {
  if ((self = [super init])) {
    if ([bookmarkBarBookmarksTargetNode
            isKindOfClass:[ArcBookmarkTreeNode class]]) {
      _targetNodeForBookmarkBarBookmarks = bookmarkBarBookmarksTargetNode;
    }
    if ([otherBookmarksTargetNode isKindOfClass:[ArcBookmarkTreeNode class]]) {
      _targetNodeForOtherBookmarks = otherBookmarksTargetNode;
    }
  }
  return self;
}

#include "arc/gen/stubs/ArcBookmarkImportTargets.inc"

@end

namespace arc {

ArcBookmarkTreeNode* BookmarkTreeNodeFromNode(const BookmarkNode* node) {
  if (!node) {
    return nil;
  }
  const BookmarkNode* root = node;
  while (root->parent()) {
    root = root->parent();
  }
  ArcBrowserContext* owner = nil;
  if (g_browser_process && g_browser_process->profile_manager()) {
    for (Profile* profile :
         g_browser_process->profile_manager()->GetLoadedProfiles()) {
      BookmarkModel* model =
          BookmarkModelFactory::GetForBrowserContextIfExists(profile);
      if (model && model->loaded() && model->root_node() == root) {
        owner = [ArcBrowserContext arc_contextForProfile:profile];
        break;
      }
    }
  }
  return [[ArcBookmarkTreeNode alloc] initArcWithNode:node context:owner];
}

const BookmarkNode* BookmarkNodeFromTreeNode(ArcBookmarkTreeNode* treeNode,
                                             BookmarkModel* model) {
  if (!treeNode || !model || !model->loaded()) {
    return nullptr;
  }
  return [treeNode arc_nodeInModel:model];
}

}  // namespace arc

// The selectors are declared on the class itself in the generated header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"
@implementation ArcBrowserContext (Bookmarks)

- (EngineBookmarkObservers*)arc_bookmarkObservers {
  static char kKey;
  EngineBookmarkObservers* observers = objc_getAssociatedObject(self, &kKey);
  if (!observers) {
    observers = [[EngineBookmarkObservers alloc] initWithContext:self];
    objc_setAssociatedObject(self, &kKey, observers,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return observers;
}

- (void)addBookmarkModelObserver:(id)bookmarkModelObserver {
  if (bookmarkModelObserver) {
    [[self arc_bookmarkObservers] addObserver:bookmarkModelObserver];
  }
}

- (void)removeBookmarkModelObserver:(id)bookmarkModelObserver {
  if (bookmarkModelObserver) {
    [[self arc_bookmarkObservers] removeObserver:bookmarkModelObserver];
  }
}

- (ArcBookmarkTreeNode*)getBookmarksTree {
  BookmarkModel* model = LoadedModel(self);
  return model ? [[ArcBookmarkTreeNode alloc] initArcWithNode:model->root_node()
                                                      context:self]
               : nil;
}

- (BOOL)addBookmark:(id)bookmark
              withUrl:(id)url
           withParent:(id)parent
    withIndexInParent:(NSInteger)index
             withUuid:(id)uuid {
  BookmarkModel* model = LoadedModel(self);
  if (!model) {
    return NO;
  }
  const BookmarkNode* parentNode = ResolveParent(model, parent);
  GURL gurl = URLFromArgument(url);
  std::optional<base::Uuid> nodeUuid = NewNodeUuid(uuid);
  if (!parentNode || !gurl.is_valid() ||
      (nodeUuid && UuidInUse(model, *nodeUuid))) {
    return NO;
  }
  return model->AddURL(parentNode, InsertionIndex(parentNode, index),
                       TitleFromArgument(bookmark), gurl, nullptr,
                       std::nullopt, nodeUuid, /*added_by_user=*/true) !=
         nullptr;
}

- (BOOL)addBookmarkFolder:(id)bookmarkFolder
               withParent:(id)parent
        withIndexInParent:(NSInteger)index
                 withUuid:(id)uuid {
  BookmarkModel* model = LoadedModel(self);
  if (!model) {
    return NO;
  }
  const BookmarkNode* parentNode = ResolveParent(model, parent);
  std::optional<base::Uuid> nodeUuid = NewNodeUuid(uuid);
  if (!parentNode || (nodeUuid && UuidInUse(model, *nodeUuid))) {
    return NO;
  }
  return model->AddFolder(parentNode, InsertionIndex(parentNode, index),
                          TitleFromArgument(bookmarkFolder), nullptr,
                          std::nullopt, nodeUuid) != nullptr;
}

- (BOOL)editBookmark:(id)editBookmark withNewURL:(id)newURL {
  BookmarkModel* model = LoadedModel(self);
  const BookmarkNode* node = ResolveNode(model, editBookmark);
  GURL gurl = URLFromArgument(newURL);
  if (!IsEditable(model, node) || !node->is_url() || !gurl.is_valid()) {
    return NO;
  }
  model->SetURL(node, gurl, bookmarks::metrics::BookmarkEditSource::kUser);
  return YES;
}

- (BOOL)renameBookmark:(id)renameBookmark withTitle:(id)title {
  BookmarkModel* model = LoadedModel(self);
  const BookmarkNode* node = ResolveNode(model, renameBookmark);
  if (!IsEditable(model, node) || ![title isKindOfClass:[NSString class]]) {
    return NO;
  }
  model->SetTitle(node, TitleFromArgument(title),
                  bookmarks::metrics::BookmarkEditSource::kUser);
  return YES;
}

- (BOOL)moveBookmark:(id)moveBookmark
           newParent:(id)newParent
             atIndex:(NSInteger)index {
  BookmarkModel* model = LoadedModel(self);
  if (!model) {
    return NO;
  }
  const BookmarkNode* node = ResolveNode(model, moveBookmark);
  const BookmarkNode* parentNode = ResolveParent(model, newParent);
  if (!IsEditable(model, node) || !parentNode ||
      parentNode->HasAncestor(node)) {
    return NO;
  }
  model->Move(node, parentNode, InsertionIndex(parentNode, index));
  return YES;
}

// `parent` only has to match when it names a node.
- (BOOL)removeBookmark:(id)bookmark withParent:(id)parent {
  BookmarkModel* model = LoadedModel(self);
  const BookmarkNode* node = ResolveNode(model, bookmark);
  if (!IsEditable(model, node)) {
    return NO;
  }
  if (const BookmarkNode* parentNode = ResolveNode(model, parent);
      parentNode && parentNode != node->parent()) {
    return NO;
  }
  model->Remove(node, bookmarks::metrics::BookmarkEditSource::kUser,
                FROM_HERE);
  return YES;
}

- (void)clearBookmarks {
  if (BookmarkModel* model = LoadedModel(self)) {
    model->RemoveAllUserBookmarks(FROM_HERE);
  }
}

- (BOOL)isBookmarked:(id)bookmarked {
  BookmarkModel* model = LoadedModel(self);
  GURL gurl = URLFromArgument(bookmarked);
  return model && gurl.is_valid() && model->IsBookmarked(gurl);
}

@end
#pragma clang diagnostic pop
