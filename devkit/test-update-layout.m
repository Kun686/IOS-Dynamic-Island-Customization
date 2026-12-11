#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

static BOOL loadPage(WebView *web, NSURLRequest *request, NSString *expression) {
    [web.mainFrame loadRequest:request];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4];
    do {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        if ([[web stringByEvaluatingJavaScriptFromString:expression] isEqualToString:@"complete"]) return YES;
    } while (deadline.timeIntervalSinceNow > 0);
    return NO;
}

static BOOL savePreview(WebView *web, NSString *output) {
    NSBitmapImageRep *rep = [web bitmapImageRepForCachingDisplayInRect:web.bounds];
    [web cacheDisplayInRect:web.bounds toBitmapImageRep:rep];
    return [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:output atomically:YES];
}

// Host WebKit can lay out the delivered site without a running iOS simulator.
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        NSApplication *app = [NSApplication sharedApplication];
        NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:argv[1]]];
        NSString *output = [NSString stringWithUTF8String:argv[2]];
        for (NSString *appearance in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
            app.appearance = [NSAppearance appearanceNamed:appearance];
            for (NSNumber *width in @[@320, @390, @699, @700, @800]) {
                WebView *web = [[WebView alloc] initWithFrame:NSMakeRect(0, 0, width.doubleValue, 844)
                                                  frameName:nil groupName:nil];
                web.appearance = app.appearance;
                web.preferences.privateBrowsingEnabled = YES;
                if (!loadPage(web, [NSURLRequest requestWithURL:url], @"document.querySelector('.action') && document.readyState")) return 3;
                NSString *json = [web stringByEvaluatingJavaScriptFromString:
                    @"JSON.stringify((function(){"
                    "const link=document.querySelector('main a.action'), box=link.getBoundingClientRect(), root=document.documentElement;"
                    "return {width:root.clientWidth,scroll:root.scrollWidth,height:box.height,bottom:box.bottom,"
                    "qr:document.querySelector('.scan').offsetWidth>0,qrPixels:document.querySelector('.scan img').naturalWidth,"
                    "steps:document.querySelectorAll('.install-steps li').length,date:!!document.querySelector('.release-meta time'),"
                    "size:document.querySelector('[data-bytes]').dataset.bytes,oldTerms:/构建|可选更新/.test(document.body.innerText),"
                    "buttons:document.querySelectorAll('main a.action').length,image:document.querySelector('img').naturalWidth>0,"
                    "admin:!!document.querySelector('a[href*=admin]'),dark:matchMedia('(prefers-color-scheme: dark)').matches};})())"];
                NSDictionary *m = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                  options:0 error:NULL];
                printf("WebKit %s: %s\n", width.stringValue.UTF8String, json.UTF8String);
                if ([m[@"width"] intValue] != width.intValue || [m[@"scroll"] intValue] > width.intValue ||
                    [m[@"bottom"] doubleValue] > 700 || [m[@"height"] doubleValue] < 44 ||
                    [m[@"buttons"] intValue] != 1 || ![m[@"image"] boolValue] || [m[@"admin"] boolValue] ||
                    [m[@"steps"] intValue] != 3 || ![m[@"date"] boolValue] || [m[@"size"] intValue] <= 0 ||
                    [m[@"qr"] boolValue] != (width.intValue >= 700) || [m[@"qrPixels"] intValue] < 132 || [m[@"oldTerms"] boolValue] ||
                    [m[@"dark"] boolValue] != [appearance isEqual:NSAppearanceNameDarkAqua]) return 4;
                if ([appearance isEqual:NSAppearanceNameAqua]) {
                    if (width.intValue == 390 && !savePreview(web, output)) return 5;
                    if (width.intValue == 800 && !savePreview(web, [output.stringByDeletingPathExtension stringByAppendingString:@"-桌面.png"])) return 5;
                }
                NSString *disclosed = [web stringByEvaluatingJavaScriptFromString:
                    @"document.querySelector('.system-support summary').click();"
                    "document.querySelector('.system-support').open && document.querySelector('.system-support p').offsetHeight>0"];
                if (![disclosed isEqualToString:@"true"]) return 6;
                if (width.intValue == 390 && [appearance isEqual:NSAppearanceNameAqua]) {
                    NSString *password = NSProcessInfo.processInfo.environment[@"IK_LAYOUT_PASSWORD"];
                    NSString *auth = [@"admin:" stringByAppendingString:password];
                    NSString *basic = [[auth dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
                    NSMutableURLRequest *report = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"admin.php?tab=stats" relativeToURL:url]];
                    [report setValue:[@"Basic " stringByAppendingString:basic] forHTTPHeaderField:@"Authorization"];
                    if (!loadPage(web, report, @"document.querySelector('.record-scroll table') && document.readyState")) return 7;
                    NSString *usable = [web stringByEvaluatingJavaScriptFromString:
                        @"const table=document.querySelector('.record-scroll'); table.scrollLeft=1000;"
                        "document.documentElement.scrollWidth===390 && table.scrollLeft>0 && document.querySelectorAll('thead th').length===6 && "
                        "document.querySelectorAll('.daily-opens li').length===14 && document.querySelector('.daily-opens rect[height=\"60\"]')!==null"];
                    if (![usable isEqualToString:@"true"]) return 8;
                    printf("WebKit 390: private six-column table scrolls locally, 14 daily bars render\n");
                }
                [web close];
            }
        }
    }
    return 0;
}
