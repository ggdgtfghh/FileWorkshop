#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <MobileCoreServices/MobileCoreServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <Security/Security.h>
#import <ImageIO/ImageIO.h>
#import <sys/stat.h>
#import <errno.h>
#import <unistd.h>
#import "fw_zip.h"
#import "fw_archive.h"
#import "fw_arsc.h"
#import "fw_dex.h"
#import "fw_apksign.h"
#import "fw_axml.h"
#import "fw_crypto.h"

#import "FWCommon.h"

#pragma mark - Search Helpers

NSArray<NSDictionary *> *FWFindSimilarRanges(NSString *text, NSString *query, NSUInteger maxResults) {
    if (!text.length || !query.length) return @[];
    NSString *q = [query lowercaseString];
    NSString *t = [text lowercaseString];
    if (t.length != text.length || q.length != query.length) { t = text; q = query; }
    NSUInteger tn = t.length, qn = q.length;
    if (!tn || !qn || qn > 160) return @[];
    NSMutableArray<NSDictionary *> *accepted = [NSMutableArray array];
    // 1) 连续原文完全一致（最高优先级）
    NSUInteger cursor = 0;
    while (cursor < tn && accepted.count < maxResults) {
        NSRange r = [t rangeOfString:q options:0 range:NSMakeRange(cursor, tn - cursor)];
        if (r.location == NSNotFound) break;
        [accepted addObject:@{@"range": [NSValue valueWithRange:r], @"score": @1000.0}];
        cursor = r.location + MAX((NSUInteger)1, r.length);
    }
    // 2) 跳字相近匹配：例如搜「你好」也能命中「你真好」「你你真好」；搜「我是人类」可命中夹在长句中的原文
    if (accepted.count < maxResults && qn >= 2 && tn <= 5000000) {
        NSUInteger maxGap = MAX((NSUInteger)2, qn);
        if (maxGap > 16) maxGap = 16;
        NSUInteger maxSpan = qn + maxGap;
        unichar *qbuf = (unichar *)malloc(qn * sizeof(unichar));
        unichar *tbuf = (unichar *)malloc(tn * sizeof(unichar));
        if (qbuf && tbuf) {
            [q getCharacters:qbuf range:NSMakeRange(0, qn)];
            [t getCharacters:tbuf range:NSMakeRange(0, tn)];
            NSMutableArray<NSDictionary *> *cand = [NSMutableArray array];
            NSUInteger candCap = 1800;
            for (NSUInteger i = 0; i < tn && cand.count < candCap; i++) {
                if (tbuf[i] != qbuf[0]) continue;
                NSUInteger qi = 1, j = i + 1;
                NSUInteger limit = MIN(tn, i + maxSpan);
                while (qi < qn && j < limit) {
                    if (tbuf[j] == qbuf[qi]) qi++;
                    j++;
                }
                if (qi == qn) {
                    NSRange r = NSMakeRange(i, j - i);
                    NSUInteger extra = r.length - qn;
                    double score = 800.0 - MIN(extra, (NSUInteger)20) * 15.0 + (double)qn;
                    [cand addObject:@{@"range": [NSValue valueWithRange:r], @"score": @(score)}];
                }
            }
            [cand sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                double sa = [a[@"score"] doubleValue], sb = [b[@"score"] doubleValue];
                if (fabs(sa - sb) > 0.001) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
                NSRange ra = [a[@"range"] rangeValue], rb = [b[@"range"] rangeValue];
                if (ra.location != rb.location) return ra.location < rb.location ? NSOrderedAscending : NSOrderedDescending;
                return NSOrderedSame;
            }];
            for (NSDictionary *d in cand) {
                if (accepted.count >= maxResults) break;
                NSRange r = [d[@"range"] rangeValue];
                BOOL overlaps = NO;
                for (NSDictionary *e in accepted) {
                    NSRange er = [e[@"range"] rangeValue];
                    if (NSIntersectionRange(r, er).length > 0) { overlaps = YES; break; }
                }
                if (!overlaps) [accepted addObject:d];
            }
        }
        if (qbuf) free(qbuf);
        if (tbuf) free(tbuf);
    }
    [accepted sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double sa = [a[@"score"] doubleValue], sb = [b[@"score"] doubleValue];
        if (fabs(sa - sb) > 0.001) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        NSRange ra = [a[@"range"] rangeValue], rb = [b[@"range"] rangeValue];
        if (ra.location != rb.location) return ra.location < rb.location ? NSOrderedAscending : NSOrderedDescending;
        if (ra.length != rb.length) return ra.length < rb.length ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    return accepted;
}

NSString *FWSearchSnippet(NSString *text, NSRange range) {
    if (!text.length || range.location == NSNotFound || NSMaxRange(range) > text.length) return @"";
    NSUInteger start = range.location > 10 ? range.location - 10 : 0;
    NSUInteger end = MIN(text.length, NSMaxRange(range) + 10);
    NSString *s = [text substringWithRange:NSMakeRange(start, end - start)];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    if (s.length > 26) s = [[s substringToIndex:24] stringByAppendingString:@"…"];
    return [NSString stringWithFormat:@"%@%@%@", start > 0 ? @"…" : @"", s, end < text.length ? @"…" : @""];
}

@implementation FWSearchResultBar
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = FWColor(0xF2F6FC, 1);
        self.layer.borderColor = FWColor(0xDCE6F2, 1).CGColor;
        self.layer.borderWidth = 0.5;
        _scroll = [UIScrollView new]; _scroll.showsHorizontalScrollIndicator = NO; _scroll.showsVerticalScrollIndicator = NO;
        [self addSubview:_scroll];
        _msgLabel = [UILabel new]; _msgLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        _msgLabel.textColor = FWColor(0x6B778A, 1); _msgLabel.textAlignment = NSTextAlignmentCenter; _msgLabel.hidden = YES;
        [self addSubview:_msgLabel];
        _chips = [NSMutableArray array];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.scroll.frame = self.bounds;
    self.msgLabel.frame = CGRectInset(self.bounds, 14, 0);
}
- (void)removeChips {
    for (UIButton *b in self.chips) [b removeFromSuperview];
    [self.chips removeAllObjects];
}
- (void)clear {
    [self removeChips]; self.msgLabel.hidden = YES; self.scroll.contentSize = CGSizeZero;
}
- (void)showMessage:(NSString *)msg {
    [self removeChips]; self.msgLabel.text = msg ?: @""; self.msgLabel.hidden = NO; self.scroll.contentSize = CGSizeZero;
}
- (void)showTitles:(NSArray<NSString *> *)titles selected:(NSInteger)selected {
    [self removeChips]; self.msgLabel.hidden = YES;
    UIFont *f = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    CGFloat x = 10, h = 44, chipH = 30;
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSString *title = titles[i];
        CGFloat tw = [title sizeWithAttributes:@{NSFontAttributeName: f}].width + 24;
        tw = MIN(MAX(tw, 54), 200);
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = (NSInteger)i;
        [b setTitle:title forState:UIControlStateNormal];
        b.titleLabel.font = f; b.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        b.titleLabel.textAlignment = NSTextAlignmentCenter;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
        b.frame = CGRectMake(x, (h - chipH) / 2.0, tw, chipH);
        b.layer.cornerRadius = chipH / 2.0;
        b.backgroundColor = FWColor(0xE5F0FD, 1);
        [b setTitleColor:FWColor(0x1D6FC4, 1) forState:UIControlStateNormal];
        [b addTarget:self action:@selector(chipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.scroll addSubview:b]; [self.chips addObject:b];
        x += tw + 8;
    }
    self.scroll.contentSize = CGSizeMake(x + 4, h);
    [self selectIndex:selected];
}
- (void)selectIndex:(NSInteger)index {
    for (NSUInteger i = 0; i < self.chips.count; i++) {
        UIButton *b = self.chips[i];
        if ((NSInteger)i == index) {
            b.backgroundColor = FWColor(0x258FE0, 1);
            [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        } else {
            b.backgroundColor = FWColor(0xE5F0FD, 1);
            [b setTitleColor:FWColor(0x1D6FC4, 1) forState:UIControlStateNormal];
        }
    }
    if (index >= 0 && index < (NSInteger)self.chips.count) {
        [self.scroll scrollRectToVisible:self.chips[index].frame animated:YES];
    }
}
- (void)chipTapped:(UIButton *)sender {
    if (self.onSelect) self.onSelect(sender.tag);
}
@end
