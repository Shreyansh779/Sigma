// SGMixAnalysis.h says what this does. The address and the sections' use are Retrine's (GPL-3.0).
#import "SGMixAnalysis.h"
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"

static const double kLoud = 3;           // dB under the loudest section, still loud
static const double kQuietOpening = 5;   // dB an opening is under what follows for it to be left out
static const double kLongestOpening = 12, kShortestOpening = 4;

static double number(id value) {
    double number = [value isKindOfClass:NSNumber.class] ? [value doubleValue] : NAN;
    return isfinite(number) ? number : NAN;
}

static NSArray *dictionaries(id value) {
    if (![value isKindOfClass:NSArray.class]) return @[];
    return [value filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id item, NSDictionary *bindings) {
        return [item isKindOfClass:NSDictionary.class];
    }]];
}

@implementation SGMixAnalysis
- (instancetype)initWithData:(NSData *)data {
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (!(self = [super init]) || ![root isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *track = [root[@"track"] isKindOfClass:NSDictionary.class] ? root[@"track"] : @{};
    double tempo = number(track[@"tempo"]);
    _tempo = tempo > 20 && tempo < 400 ? tempo : 0;
    NSMutableArray *bars = [NSMutableArray array];
    for (NSDictionary *bar in dictionaries(root[@"bars"])) {
        double start = number(bar[@"start"]);
        if (start >= 0) [bars addObject:@(start)];
    }
    _bars = bars;
    double loudest = -INFINITY, end = NAN;
    NSArray *sections = dictionaries(root[@"sections"]);
    for (NSDictionary *section in sections) loudest = fmax(loudest, number(section[@"loudness"]));
    for (NSDictionary *section in sections) {
        if (number(section[@"loudness"]) >= loudest - kLoud) end = number(section[@"start"]) + number(section[@"duration"]);
    }
    _windsDown = isfinite(end) ? end : 0;
    if (sections.count > 1) {
        double second = number(sections[1][@"start"]);
        if (second >= kShortestOpening && second <= kLongestOpening
            && number(sections[1][@"loudness"]) - number(sections[0][@"loudness"]) >= kQuietOpening) _getsGoing = second;
    }
    return self;
}
- (double)barNear:(double)seconds {
    double best = -1;
    for (NSNumber *bar in _bars) {
        double off = fabs(bar.doubleValue - seconds);
        if (off <= 3 && (best < 0 || off < fabs(best - seconds))) best = bar.doubleValue;
    }
    return best;
}
@end

static NSCache<NSString *, id> *answers(void) {   // NSNull while asked, or where there is none
    static NSCache *cache;
    if (!cache) {
        cache = [NSCache new];
        cache.countLimit = 50;
    }
    return cache;
}

void SGMixAnalysisRequest(NSString *uri) {
    static NSString *const prefix = @"spotify:track:";
    NSString *identifier = [uri hasPrefix:prefix] ? [uri substringFromIndex:prefix.length] : nil;
    if (!identifier.length || [answers() objectForKey:uri]) return;
    if ([identifier rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet.invertedSet].location != NSNotFound) return;
    [answers() setObject:NSNull.null forKey:uri];
    SGSpclientHeaders(^(NSDictionary<NSString *, NSString *> *headers) {
        NSString *address = [NSString stringWithFormat:@"https://spclient.wg.spotify.com/audio-attributes/v1/audio-analysis/%@?format=json", identifier];
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
        request.timeoutInterval = 15;
        request.allHTTPHeaderFields = headers;
        [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            SGMixAnalysis *analysis = status == 200 && data.length && data.length < 8 * 1024 * 1024 ? [[SGMixAnalysis alloc] initWithData:data] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                SGLog(@"automix: Spotify's analysis: status %ld, %.1f BPM, %lu bars, winds down at %.1f s, gets going at %.1f s",
                      (long)status, analysis.tempo, (unsigned long)analysis.bars.count, analysis.windsDown, analysis.getsGoing);
                if (analysis) [answers() setObject:analysis forKey:uri];
            });
        }] resume];
    });
}

SGMixAnalysis *SGMixAnalysisOf(NSString *uri) {
    id answer = uri ? [answers() objectForKey:uri] : nil;
    return [answer isKindOfClass:SGMixAnalysis.class] ? answer : nil;
}
