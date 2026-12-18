// The section headings of a native page's list, remembered by row, for the pages that collapse a row by the
// heading above it (Album.x, Artist.x). Adapted from Retrine's Native/Declutter (GPL-3.0).
//
// A row's section is only answered when every row from its heading down to it has been sized, and the rows a
// list inserts, deletes, moves or reloads are forgotten (ListUpdates.x), so content loading in later can no
// longer shift a remembered heading onto the wrong rows.
#import <UIKit/UIKit.h>

// Records the row's heading (@"" for a row that is not one) and answers the title of the section it falls
// under, nil above the first heading or while a row between it and its heading is unsized.
NSString *SGNativeSectionOf(UICollectionView *list, NSIndexPath *path, NSString *heading);

// A page's section switches: a title matched whole, or as a prefix, case ignored.
typedef struct { __unsafe_unretained NSString *title, *key; BOOL prefix; } SGNativeSection;
// Whether the first section matching `title` has its switch on.
BOOL SGNativeSectionHidden(const SGNativeSection *sections, size_t count, NSString *title);
BOOL SGNativeAnySectionSwitch(const SGNativeSection *sections, size_t count);

// From a list cell's preferredLayoutAttributesFittingAttributes: collapses the row to no height, clipped, or gives
// a reused row clipped by an earlier collapse its own clipping back. A row another hook has already collapsed
// (height 0) is left collapsed. Every native page that collapses rows goes through this, so one page's hook
// never undoes another's on the same cell class.
UICollectionViewLayoutAttributes *SGNativeCollapseRow(UICollectionViewCell *cell, UICollectionViewLayoutAttributes *result, BOOL collapse);

void SGNativeForgetList(UICollectionView *list);
void SGNativeForgetItems(UICollectionView *list, NSArray<NSIndexPath *> *paths, BOOL shiftsFollowingItems);
void SGNativeForgetItemRange(UICollectionView *list, NSInteger section, NSRange range);
void SGNativeForgetSections(UICollectionView *list, NSIndexSet *sections);
void SGNativeForgetSectionsFrom(UICollectionView *list, NSUInteger first);
