// Bookmarks (arccore-interface.md, Profiles area): tree, add, rename, edit,
// move, remove, isBookmarked:, clearBookmarks, live node wrappers and the
// observer, which gets only the Chromium-named callbacks it implements
// (runtime-observations.md 11.6).

#import "host.h"

@interface BookmarksProbe : NSObject
@property(nonatomic) NSUInteger added;
@property(nonatomic) NSUInteger removed;
@property(nonatomic) BOOL argumentsTyped;
@end

@implementation BookmarksProbe

- (instancetype)init {
  if ((self = [super init])) {
    _argumentsTyped = YES;
  }
  return self;
}

- (void)bookmarkNodeAddedToParent:(id)parent
                          atIndex:(NSInteger)index
                      addedByUser:(BOOL)addedByUser {
  ++self.added;
  self.argumentsTyped &= [parent isKindOfClass:[ArcBookmarkTreeNode class]] && index >= 0;
}

- (void)bookmarkNodeRemovedFromParent:(id)parent
                             oldIndex:(NSInteger)oldIndex
                                 node:(id)node
               noLongerBookmarkedURLs:(id)urls {
  ++self.removed;
  self.argumentsTyped &= [parent isKindOfClass:[ArcBookmarkTreeNode class]] &&
                         [node isKindOfClass:[ArcBookmarkTreeNode class]] &&
                         [urls isKindOfClass:[NSArray class]];
}

@end

static ArcBookmarkTreeNode* ChildWithUuid(ArcBookmarkTreeNode* parent, NSString* uuid) {
  for (ArcBookmarkTreeNode* child in parent.liveChildren) {
    if ([child.uuid isEqualToString:uuid]) {
      return child;
    }
  }
  return nil;
}

static ArcBookmarkTreeNode* BookmarkBar(ArcBrowserContext* context) {
  for (ArcBookmarkTreeNode* child in [context getBookmarksTree].liveChildren) {
    if (child.nodeType == 2) {
      return child;
    }
  }
  return nil;
}

HOST_SCENARIO(bookmarks) {
  static BookmarksProbe* probe;
  probe = [[BookmarksProbe alloc] init];
  ArcBrowserContext* context = host.context;
  [context addBookmarkModelObserver:probe];

  HostWaitUntil(10, ^{
    return (BOOL)([context getBookmarksTree] != nil);
  }, ^(BOOL loaded) {
    ArcBookmarkTreeNode* root = [context getBookmarksTree];
    HostExpect(loaded && root.isFolder && root.isValid && root.liveChildren.count >= 2,
               @"getBookmarksTree: root with permanent folders (%lu)",
               (unsigned long)root.liveChildren.count);
    ArcBookmarkTreeNode* bar = BookmarkBar(context);
    HostExpect(bar.isFolder && [bar.parentNodeID isEqualToString:root.nodeID],
               @"bookmark bar folder under the root");

    NSString* folderUuid = [NSUUID UUID].UUIDString.lowercaseString;
    NSString* bookmarkUuid = [NSUUID UUID].UUIDString.lowercaseString;
    NSString* secondUuid = [NSUUID UUID].UUIDString.lowercaseString;
    NSURL* url = [NSURL URLWithString:@"https://bookmarks.arc-alive.test/one"];
    NSURL* newURL = [NSURL URLWithString:@"https://bookmarks.arc-alive.test/edited"];

    HostExpect([context addBookmarkFolder:@"arc-alive folder"
                               withParent:bar
                        withIndexInParent:0
                                 withUuid:folderUuid],
               @"addBookmarkFolder: under the bar");
    HostExpect(![context addBookmarkFolder:@"duplicate"
                                withParent:bar
                         withIndexInParent:0
                                  withUuid:folderUuid],
               @"addBookmarkFolder: rejects a UUID in use");
    HostExpect([context addBookmark:@"arc-alive one"
                            withUrl:url
                         withParent:folderUuid
                  withIndexInParent:-1
                           withUuid:bookmarkUuid],
               @"addBookmark: into the folder by UUID");
    HostExpect([context addBookmark:@"arc-alive two"
                            withUrl:@"https://bookmarks.arc-alive.test/two"
                         withParent:folderUuid
                  withIndexInParent:0
                           withUuid:secondUuid],
               @"addBookmark: at index 0 with a string URL");

    ArcBookmarkTreeNode* folder = ChildWithUuid(BookmarkBar(context), folderUuid);
    NSArray* children = folder.liveChildren;
    ArcBookmarkTreeNode* first = children.firstObject;
    ArcBookmarkTreeNode* bookmark = ChildWithUuid(folder, bookmarkUuid);
    HostExpect(folder.isFolder && folder.index == 0 && children.count == 2 &&
                   [first.uuid isEqualToString:secondUuid],
               @"folder holds both bookmarks in index order");
    HostExpect(bookmark.isUrl && [bookmark.url isEqual:url] &&
                   [bookmark.title isEqualToString:@"arc-alive one"] && bookmark.index == 1 &&
                   [bookmark.parentNodeID isEqualToString:folder.nodeID] &&
                   [bookmark.dateAdded isKindOfClass:[NSDate class]],
               @"bookmark node properties");
    HostExpect([context isBookmarked:url], @"isBookmarked: YES for the URL");

    HostExpect([context renameBookmark:bookmark withTitle:@"renamed"] &&
                   [bookmark.title isEqualToString:@"renamed"],
               @"renameBookmark: and the live wrapper follows");
    HostExpect([context editBookmark:bookmarkUuid withNewURL:newURL] &&
                   [bookmark.url isEqual:newURL] && ![context isBookmarked:url] &&
                   [context isBookmarked:newURL],
               @"editBookmark:withNewURL:");
    HostExpect(![context renameBookmark:bar withTitle:@"nope"],
               @"permanent folders cannot be renamed");

    HostExpect([context moveBookmark:bookmark newParent:bar atIndex:0] &&
                   [bookmark.parentNodeID isEqualToString:bar.nodeID] && bookmark.index == 0,
               @"moveBookmark:newParent:atIndex:");
    HostExpect(![context moveBookmark:folder newParent:folderUuid atIndex:0],
               @"a folder cannot move into itself");

    HostExpect([context removeBookmark:bookmark withParent:bar] && !bookmark.isValid &&
                   ![context isBookmarked:newURL],
               @"removeBookmark:withParent: invalidates the wrapper");
    HostExpect(![context removeBookmark:bookmarkUuid withParent:nil],
               @"removing a removed bookmark fails");

    HostAfter(0.3, ^{
      HostExpect(probe.added > 0 && probe.removed > 0 && probe.argumentsTyped,
                 @"observer gets bookmarkNodeAdded/Removed with node arguments "
                 @"(%lu added, %lu removed); unimplemented callbacks are skipped",
                 (unsigned long)probe.added, (unsigned long)probe.removed);
      [context clearBookmarks];
      ArcBookmarkTreeNode* clearedBar = BookmarkBar(context);
      HostExpect(clearedBar.liveChildren.count == 0 && !folder.isValid,
                 @"clearBookmarks removes user bookmarks");
      [context removeBookmarkModelObserver:probe];
      done();
    });
  });
}
