#import "Headings.h"
#import "Core/SGPrefs.h"
#import <objc/runtime.h>

// One section of a list: the rows sized so far, the ones that are headings and their titles, and the row count
// they were sized against.
@interface SGHeadingIndex : NSObject {
@public
    NSMutableIndexSet *sized, *starts;
    NSMutableDictionary<NSNumber *, NSString *> *titles;
    NSInteger count;
}
@end

@implementation SGHeadingIndex
- (instancetype)init {
    if ((self = [super init])) {
        sized = [NSMutableIndexSet indexSet];
        starts = [NSMutableIndexSet indexSet];
        titles = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)forgetRange:(NSRange)range {
    [starts enumerateIndexesInRange:range options:0 usingBlock:^(NSUInteger item, BOOL *stop) {
        [self->titles removeObjectForKey:@(item)];
    }];
    [starts removeIndexesInRange:range];
    [sized removeIndexesInRange:range];
}
@end

static char kSections, kClipKey;

UICollectionViewLayoutAttributes *SGNativeCollapseRow(UICollectionViewCell *cell, UICollectionViewLayoutAttributes *result, BOOL collapse) {
    NSNumber *own = objc_getAssociatedObject(cell, &kClipKey);   // the clipping the row had before a collapse
    if (collapse) {
        if (!own) objc_setAssociatedObject(cell, &kClipKey, @(cell.clipsToBounds), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        result.size = CGSizeMake(result.size.width, 0);
        cell.clipsToBounds = YES;
    } else if (own && result.size.height > 0) {
        // Rows are reused: one collapsed for a hidden section and then handed a shown one kept clipping its content.
        cell.clipsToBounds = own.boolValue;
        objc_setAssociatedObject(cell, &kClipKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return result;
}

static NSMutableDictionary<NSNumber *, SGHeadingIndex *> *sectionsOf(UICollectionView *list) {
    return objc_getAssociatedObject(list, &kSections);
}

void SGNativeForgetList(UICollectionView *list) {
    if (sectionsOf(list)) objc_setAssociatedObject(list, &kSections, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void SGNativeForgetItems(UICollectionView *list, NSArray<NSIndexPath *> *paths, BOOL shiftsFollowingItems) {
    NSDictionary *sections = sectionsOf(list);
    if (!sections) return;
    for (NSIndexPath *path in paths) {
        SGHeadingIndex *index = sections[@(path.section)];
        if (!index) continue;
        NSUInteger first = path.item, last = shiftsFollowingItems ? index->sized.lastIndex : first;
        if (last == NSNotFound || last < first) continue;
        [index forgetRange:NSMakeRange(first, last - first + 1)];
    }
}

void SGNativeForgetItemRange(UICollectionView *list, NSInteger section, NSRange range) {
    [sectionsOf(list)[@(section)] forgetRange:range];
}

void SGNativeForgetSections(UICollectionView *list, NSIndexSet *sections) {
    NSMutableDictionary *known = sectionsOf(list);
    [sections enumerateIndexesUsingBlock:^(NSUInteger section, BOOL *stop) {
        [known removeObjectForKey:@(section)];
    }];
}

void SGNativeForgetSectionsFrom(UICollectionView *list, NSUInteger first) {
    NSMutableDictionary *known = sectionsOf(list);
    for (NSNumber *section in known.allKeys)
        if (section.unsignedIntegerValue >= first) [known removeObjectForKey:section];
}

NSString *SGNativeSectionOf(UICollectionView *list, NSIndexPath *path, NSString *heading) {
    NSMutableDictionary *sections = sectionsOf(list);
    if (!sections) {
        sections = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(list, &kSections, sections, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // A list fed by a diffable data source changes its rows without the calls ListUpdates.x hears, but its row
    // count still moves with them: a section whose count changed is sized afresh. Not asked mid-update, where
    // asking the list for its counts early is what makes UIKit throw over an inconsistent batch.
    BOOL settled = !list.hasUncommittedUpdates;
    NSInteger count = settled && path.section < list.numberOfSections ? [list numberOfItemsInSection:path.section] : -1;
    SGHeadingIndex *index = sections[@(path.section)];
    if (!index || (count >= 0 && index->count >= 0 && index->count != count)) {
        sections[@(path.section)] = index = [SGHeadingIndex new];
        index->count = count;
    } else if (index->count < 0) {
        index->count = count;   // first heard mid-update: the count is taken once it is settled
    }
    NSUInteger item = path.item;
    [index->sized addIndex:item];
    if (heading.length) {
        [index->starts addIndex:item];
        index->titles[@(item)] = heading;
        return heading;
    }
    if ([index->starts containsIndex:item]) {
        [index->starts removeIndex:item];
        [index->titles removeObjectForKey:@(item)];
    }
    NSUInteger start = [index->starts indexLessThanIndex:item];
    return start != NSNotFound && [index->sized containsIndexesInRange:NSMakeRange(start, item - start + 1)]
        ? index->titles[@(start)] : nil;
}

BOOL SGNativeSectionHidden(const SGNativeSection *sections, size_t count, NSString *title) {
    for (size_t i = 0; i < count; i++) {
        NSString *wanted = sections[i].title;
        BOOL match = sections[i].prefix
            ? [title.lowercaseString hasPrefix:wanted.lowercaseString]
            : [title caseInsensitiveCompare:wanted] == NSOrderedSame;
        if (match) return SGHidden(sections[i].key);
    }
    return NO;
}

BOOL SGNativeAnySectionSwitch(const SGNativeSection *sections, size_t count) {
    for (size_t i = 0; i < count; i++) {
        if (SGHidden(sections[i].key)) return YES;
    }
    return NO;
}
