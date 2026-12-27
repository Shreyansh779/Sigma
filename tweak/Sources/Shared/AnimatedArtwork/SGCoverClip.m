// SGCoverClip.h says what this draws.
#import "SGCoverClip.h"

// Shares of the cover's side: how far in from an edge its fade reaches, and how deep a strip gives its colour.
static const CGFloat kFade = 0.18, kStrip = 0.03;
// The edge's colour is taken down to this much of itself, so the white clock reads over a light cover.
static const CGFloat kDarken = 0.35;

// Fades the cover's edge at `edge` into that edge's average colour, which fills everything past it. `inward`
// is 1 for the bottom edge and -1 for the top: Core Graphics counts up from the bottom, the bitmap's rows down
// from the top.
static void fadeEdge(CGContextRef context, CGFloat edge, CGFloat inward, CGFloat side) {
    const uint8_t *data = CGBitmapContextGetData(context);
    size_t width = CGBitmapContextGetWidth(context), height = CGBitmapContextGetHeight(context), stride = CGBitmapContextGetBytesPerRow(context);
    size_t rows = MAX((size_t)(side * kStrip), 1), first = height - (size_t)edge - (inward > 0 ? rows : 0);
    uint64_t blue = 0, green = 0, red = 0;
    for (size_t y = first; y < first + rows; y++) {
        for (size_t x = 0; x < width; x++) {
            const uint8_t *pixel = data + y * stride + x * 4;
            blue += pixel[0];
            green += pixel[1];
            red += pixel[2];
        }
    }
    CGFloat scale = kDarken / (255.0 * rows * width), r = red * scale, g = green * scale, b = blue * scale;
    CGFloat colors[] = {r, g, b, 1, r, g, b, 0}, locations[] = {0, 1};
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGGradientRef fade = CGGradientCreateWithColorComponents(space, colors, locations, 2);
    CGContextDrawLinearGradient(context, fade, CGPointMake(0, edge), CGPointMake(0, edge + inward * side * kFade),
                                kCGGradientDrawsBeforeStartLocation);
    CGGradientRelease(fade);
    CGColorSpaceRelease(space);
}

CGImageRef SGCoverClipFrame(CGImageRef cover, CGSize size) {
    if (!cover) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, (size_t)size.width, (size_t)size.height, 8, 0, space,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    if (!context) return NULL;
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    // A cover that is not square fills the square, its excess running off the sides or under the fades.
    CGFloat side = size.width, width = CGImageGetWidth(cover), height = CGImageGetHeight(cover);
    CGFloat scale = side / MIN(width, height);
    CGContextDrawImage(context, CGRectMake((side - width * scale) / 2, (size.height - height * scale) / 2, width * scale, height * scale), cover);
    CGFloat bottom = floor((size.height - side) / 2);
    fadeEdge(context, bottom, 1, side);
    fadeEdge(context, bottom + side, -1, side);
    CGImageRef frame = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return frame;
}
