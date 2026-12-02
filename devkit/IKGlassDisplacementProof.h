static uint32_t stripePixel(CGFloat x, CGFloat y) {
    int diagonal = ((int)floor(x - 0.72 * y) % 22 + 22) % 22;
    if ((int)floor(x + 40) % 37 == 0) return 0xff72dafa;
    if (diagonal < 3) return 0xffdae8bb;
    return diagonal < 11 ? 0xff78542c : 0xff67482d;
}

// Rasterize our filter's installed RG map against a known local texture.
static id installedMap(IKGlassSurface *glass) {
    UIView *lens = [glass valueForKey:@"lens"];
    return [lens.layer.filters.firstObject valueForKey:@"inputMaskImage"];
}

static void verifyStripeRefraction(IKGlassSurface *glass, BOOL save) {
    CGImageRef map = (__bridge CGImageRef)installedMap(glass);
    check(map != NULL && [glass.materialStatus isEqual:@"displacementConfigured"], "installed RG displacement image");
    size_t w = CGImageGetWidth(map), h = CGImageGetHeight(map);
    NSData *data = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(map)));
    const uint8_t *pixels = data.bytes;
    CGRect rect = glass.bounds;
    CGFloat band = MIN(1.6 * glass.refractionWidth, MIN(rect.size.width, rect.size.height) / 2);
    NSUInteger changed = 0, center = 0;
    CGFloat top = 0, left = 0;
    size_t width = w, height = h;
    NSMutableData *panels = [NSMutableData dataWithLength:w * h * 8];
    uint32_t *buf = panels.mutableBytes;
    UIBezierPath *outline = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:glass.layer.cornerRadius];
    for (size_t y = 0; y < h; y++) for (size_t x = 0; x < w; x++) {
        CGFloat px = (x + 0.5) * rect.size.width / w, py = (y + 0.5) * rect.size.height / h;
        const uint8_t *p = pixels + y * CGImageGetBytesPerRow(map) + x * 4;
        CGFloat dx = (p[0] - 128) * band / 127, dy = (p[1] - 128) * band / 127;
        uint32_t original = stripePixel(px, py);
        uint32_t sample = [outline containsPoint:CGPointMake(px, py)] ? stripePixel(px + dx, py + dy) : original;
        buf[y * w * 2 + x] = original;
        buf[y * w * 2 + w + x] = sample;
        changed += sample != original;
        if (x == w / 2 && y == 0) top = dy;
        if (y == h / 2 && x == 0) left = dx;
        if (fabs(px - CGRectGetMidX(rect)) < 2 && fabs(py - CGRectGetMidY(rect)) < 2 && dx == 0 && dy == 0) center++;
    }
    check(center && top > 0 && left > 0 && changed > 8,
          "flat centre and inward-facing displacement on the straight and rounded rim");
    // At fixed output points, compare the encoded source offset to the two-interface ray.
    double angle = (55 + glass.refractionWidth) * M_PI / 180;
    for (NSNumber *fraction in @[@0.12, @0.43, @0.78]) {
        size_t y = floor(band * fraction.doubleValue * h / rect.size.height);
        double depth = (y + 0.5) * rect.size.height / h;
        double normal = asin(MAX(0, 1 - depth / band) * sin(angle));
        double bent = normal - asin(sin(normal) / 1.333);
        double expected = band * ((cos(normal) - cos(angle)) / sin(angle) * tan(bent) +
                                  0.62 * tan(asin(1.333 * sin(bent))));
        CGFloat encoded = (pixels[y * CGImageGetBytesPerRow(map) + (w / 2) * 4 + 1] - 128) * band / 127;
        check(fabs(encoded - expected) < band / 127 + 0.01, "map follows the spherical-cap ray at three depths");
    }
    printf("CPU stripe sample %.0fx%.0f band %.1f: %lu changed pixels, top %.2f pt\n",
           rect.size.width, rect.size.height, band, (unsigned long)changed, top);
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
