// Spotify's analysis of a song, asked of spclient once with the app's own headers. Main thread.
#import <Foundation/Foundation.h>

@interface SGMixAnalysis : NSObject
@property (nonatomic, readonly) double tempo;    // beats a minute
@property (nonatomic, readonly) double windsDown;   // where its last loud section ends, seconds
@property (nonatomic, readonly) double getsGoing;   // how much quiet opening may be left out, seconds; 0 for none
@property (nonatomic, readonly) NSArray<NSNumber *> *bars;   // each one's start, seconds
// The bar nearest `seconds`, -1 with none within 3 s.
- (double)barNear:(double)seconds;
@end

// Starts asking; nothing comes of it for a local file, or where Spotify has no analysis.
void SGMixAnalysisRequest(NSString *trackURI);
// nil until it is in.
SGMixAnalysis *SGMixAnalysisOf(NSString *trackURI);
