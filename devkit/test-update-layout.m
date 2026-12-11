#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

// Host WebKit can lay out the delivered site without a running iOS simulator.
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        NSApplication *app = [NSApplication sharedApplication];
        NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:argv[1]]];
        NSString *output = [NSString stringWithUTF8String:argv[2]];
        for (NSString *appearance in @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]) {
            app.appearance = [NSAppearance appearanceNamed:appearance];
            for (NSNumber *width in @[@320, @390, @800]) {
                WebView *web = [[WebView alloc] initWithFrame:NSMakeRect(0, 0, width.doubleValue, 844)
                                                  frameName:nil groupName:nil];
                web.appearance = app.appearance;
                web.preferences.privateBrowsingEnabled = YES;
                [web.mainFrame loadRequest:[NSURLRequest requestWithURL:url]];
                NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4];
                NSString *state;
                do {
                    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
                    state = [web stringByEvaluatingJavaScriptFromString:@"document.querySelector('.action') && document.readyState"];
                } while (![state isEqualToString:@"complete"] && deadline.timeIntervalSinceNow > 0);
                if (![state isEqualToString:@"complete"]) return 3;
                NSString *json = [web stringByEvaluatingJavaScriptFromString:
                    @"JSON.stringify((function(){"
                    "const link=document.querySelector('main a.action'), box=link.getBoundingClientRect(), root=document.documentElement;"
                    "return {width:root.clientWidth,scroll:root.scrollWidth,height:box.height,bottom:box.bottom,"
                    "buttons:document.querySelectorAll('main a.action').length,image:document.querySelector('img').naturalWidth>0,"
                    "admin:!!document.querySelector('a[href*=admin]'),dark:matchMedia('(prefers-color-scheme: dark)').matches};})())"];
                NSDictionary *m = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                                                  options:0 error:NULL];
                printf("WebKit %s: %s\n", width.stringValue.UTF8String, json.UTF8String);
                if ([m[@"width"] intValue] != width.intValue || [m[@"scroll"] intValue] > width.intValue ||
                    [m[@"bottom"] doubleValue] > 700 || [m[@"height"] doubleValue] < 44 ||
                    [m[@"buttons"] intValue] != 1 || ![m[@"image"] boolValue] || [m[@"admin"] boolValue] ||
                    [m[@"dark"] boolValue] != [appearance isEqual:NSAppearanceNameDarkAqua]) return 4;
                if (width.intValue == 390 && [appearance isEqual:NSAppearanceNameAqua]) {
                    NSBitmapImageRep *rep = [web bitmapImageRepForCachingDisplayInRect:web.bounds];
                    [web cacheDisplayInRect:web.bounds toBitmapImageRep:rep];
                    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                    if (![png writeToFile:output atomically:YES]) return 5;
                }
                [web close];
            }
        }
    }
    return 0;
}
