// Every change a list makes to its rows forgets the headings remembered for the rows it moves (Headings.h).
// Adapted from Retrine's Native/Declutter/ListUpdates.x (GPL-3.0). Each call is one associated-object read on a
// list no native page has asked about.
#import "Core/SGCore.h"
#import "Headings.h"

static NSRange movedRange(NSInteger from, NSInteger to) {
    NSInteger first = MIN(from, to);
    return NSMakeRange(first, MAX(from, to) - first + 1);
}

%hook UICollectionView
- (void)didMoveToWindow {
    SGNativeForgetList(self);
    %orig;
}
- (void)setDataSource:(id<UICollectionViewDataSource>)source {
    SGNativeForgetList(self);
    %orig;
}
- (void)reloadData {
    SGNativeForgetList(self);
    %orig;
}
- (void)insertItemsAtIndexPaths:(NSArray *)paths {
    SGNativeForgetItems(self, paths, YES);
    %orig;
}
- (void)deleteItemsAtIndexPaths:(NSArray *)paths {
    SGNativeForgetItems(self, paths, YES);
    %orig;
}
- (void)reloadItemsAtIndexPaths:(NSArray *)paths {
    SGNativeForgetItems(self, paths, NO);
    %orig;
}
- (void)reconfigureItemsAtIndexPaths:(NSArray *)paths {
    SGNativeForgetItems(self, paths, NO);
    %orig;
}
- (void)moveItemAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    if (from.section != to.section) SGNativeForgetItems(self, @[from, to], YES);
    else if (from.item != to.item) SGNativeForgetItemRange(self, from.section, movedRange(from.item, to.item));
    %orig;
}
- (void)insertSections:(NSIndexSet *)sections {
    SGNativeForgetSectionsFrom(self, sections.firstIndex);
    %orig;
}
- (void)deleteSections:(NSIndexSet *)sections {
    SGNativeForgetSectionsFrom(self, sections.firstIndex);
    %orig;
}
- (void)reloadSections:(NSIndexSet *)sections {
    SGNativeForgetSections(self, sections);
    %orig;
}
- (void)moveSection:(NSInteger)from toSection:(NSInteger)to {
    if (from != to) SGNativeForgetSections(self, [NSIndexSet indexSetWithIndexesInRange:movedRange(from, to)]);
    %orig;
}
%end

%ctor {
    if (!SGNativeUI()) return;
    %init;
}
