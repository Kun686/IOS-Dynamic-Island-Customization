// Test the texture coordinates actually installed on the shipping backdrop layer.
// The optional PNG is a CPU rasterization of that mesh over a known stripe pattern.
#import "IKGlassMesh.h"

static uint32_t stripePixel(CGFloat x, CGFloat y) {
    int diagonal = ((int)floor(x - 0.72 * y) % 22 + 22) % 22;
    if ((int)floor(x + 40) % 37 == 0) return 0xff72dafa;
    if (diagonal < 3) return 0xffdae8bb;
    return diagonal < 11 ? 0xff78542c : 0xff67482d;
}

static void verifyStripeRefraction(IKGlassSurface *glass, BOOL save) {
    UIView *lens = [glass valueForKey:@"lens"];
    id<IKGlassMesh> mesh = [lens.layer valueForKey:@"meshTransform"];
    check([glass.materialStatus isEqual:@"meshConfigured"] && mesh.faceCount > 0, "install the legacy compositor mesh");
    CGRect frame = lens.frame, rect = glass.bounds;
    CGFloat band = MIN(glass.refractionWidth, MIN(rect.size.height, rect.size.width) / 4);
    const int scale = 3, margin = 24;
    int width = (int)ceil(rect.size.width * scale) + margin * 2;
    int height = (int)ceil(rect.size.height * scale) + margin * 2;
    NSMutableData *pixels = [NSMutableData dataWithLength:width * 2 * height * sizeof(uint32_t)];
    uint32_t *buf = pixels.mutableBytes;
    for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) {
        uint32_t original = stripePixel((x + 0.5 - margin) / scale, (y + 0.5 - margin) / scale);
        buf[y * width * 2 + x] = buf[y * width * 2 + width + x] = original;
    }
    UIBezierPath *outline = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:glass.layer.cornerRadius];
    NSUInteger centre = 0, changed = 0, full = 0;
    CGFloat peak = 0, sidePeak = 0, centreError = 0;
    for (NSUInteger i = 0; i < mesh.faceCount; i++) {
        IKGlassFace face = [mesh faceAtIndex:i];
        CGPoint dst[4], src[4];
        for (int j = 0; j < 4; j++) {
            IKGlassVertex vertex = [mesh vertexAtIndex:face.indices[j]];
            dst[j] = CGPointMake(frame.origin.x + vertex.to.x * frame.size.width,
                                 frame.origin.y + vertex.to.y * frame.size.height);
            src[j] = CGPointMake(frame.origin.x + vertex.from.x * frame.size.width,
                                 frame.origin.y + vertex.from.y * frame.size.height);
        }
        // Each quad has a rectangular destination. Interpolate its two triangles.
        for (int y = ceil(dst[0].y * scale + margin - 0.5); y < dst[2].y * scale + margin - 0.5; y++) {
            for (int x = ceil(dst[0].x * scale + margin - 0.5); x < dst[2].x * scale + margin - 0.5; x++) {
                CGFloat px = (x + 0.5 - margin) / scale, py = (y + 0.5 - margin) / scale;
                if (![outline containsPoint:CGPointMake(px, py)]) continue;
                CGFloat u = (px - dst[0].x) / (dst[2].x - dst[0].x);
                CGFloat v = (py - dst[0].y) / (dst[2].y - dst[0].y);
                int side = u >= v ? 1 : 3;
                CGFloat a = 1 - MAX(u, v), b = fabs(u - v), c = MIN(u, v);
                CGFloat sx = a * src[0].x + b * src[side].x + c * src[2].x;
                CGFloat sy = a * src[0].y + b * src[side].y + c * src[2].y;
                uint32_t pixel = stripePixel(sx, sy);
                buf[y * width * 2 + width + x] = pixel;
                full++;
                if (pixel != buf[y * width * 2 + x]) changed++;
                // The straight top edge and the flat centre have analytic displacements.
                CGFloat midX = CGRectGetMidX(rect), midY = CGRectGetMidY(rect);
                if (fabs(px - midX) < 1 && py <= 1) peak = MAX(peak, sy - py);
                if (fabs(py - midY) < 1 && px <= 1) sidePeak = MAX(sidePeak, sx - px);
                if (fabs(px - midX) < rect.size.width * 0.15 && fabs(py - midY) < rect.size.height * 0.15) {
                    centre++;
                    centreError = MAX(centreError, hypot(sx - px, sy - py));
                }
            }
        }
    }
    check(centre > 0 && centreError < 1e-5, "texture coordinates at the centre reproduce the input");
    check(peak > 0.85 * band && peak <= band && changed > 100 && changed < full,
          "refraction moves visible stripes in a narrow band with size-independent displacement");
    check(sidePeak > 0.85 * band && sidePeak <= band, "round ends bend toward the inside along the horizontal normal");
    printf("Stripe mesh %.0fx%.0f: %lu changed pixels, peak %.2f pt, centre error %.6f pt\n",
           rect.size.width, rect.size.height, (unsigned long)changed, peak, centreError);
    NSString *path = NSProcessInfo.processInfo.environment[@"IK_GLASS_PROOF"];
    if (save && path.length) {
        CGColorSpaceRef color = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(buf, width * 2, height, 8, width * 8, color,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGImageRef image = CGBitmapContextCreateImage(ctx);
        check([UIImagePNGRepresentation([UIImage imageWithCGImage:image]) writeToFile:path atomically:YES],
              "write the input and refracted stripe panels");
        CGImageRelease(image);
        CGContextRelease(ctx);
        CGColorSpaceRelease(color);
    }
}
