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

static BOOL checkConsole(NSURL *url, NSString *folder, NSAppearance *appearance, NSInteger width) {
    BOOL light = [appearance.name isEqual:NSAppearanceNameAqua];
    NSString *auth = [@"admin:" stringByAppendingString:NSProcessInfo.processInfo.environment[@"IK_LAYOUT_PASSWORD"]];
    NSString *basic = [[auth dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    NSDictionary *fields = @{@"login": @".login input[type=password]", @"publish": @"input[name=package]",
                             @"stats": @".record-scroll table", @"avatar": @"input[name=avatar_url]", @"account": @".signout"};
    WebView *web = [[WebView alloc] initWithFrame:NSMakeRect(0, 0, width, width < 600 ? 1100 : 844)
                                          frameName:nil groupName:nil];
    web.appearance = appearance;
    web.preferences.privateBrowsingEnabled = YES;
    for (NSString *tab in @[@"login", @"publish", @"avatar", @"account", @"stats"]) {
        BOOL login = [tab isEqualToString:@"login"];
        NSString *page = [@"admin.php?tab=" stringByAppendingString:tab];
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:page relativeToURL:url]];
        if (!login) [request setValue:[@"Basic " stringByAppendingString:basic] forHTTPHeaderField:@"Authorization"];
        NSString *ready = [NSString stringWithFormat:@"document.querySelector('%@') && document.readyState", fields[tab]];
        if (!loadPage(web, request, ready)) { NSLog(@"Failed to load %@", tab); return NO; }
        NSString *check = [web stringByEvaluatingJavaScriptFromString:
            @"(function(){const root=document.documentElement, nav=document.querySelectorAll('nav [aria-current=page]');"
            "if (nav.length !== (document.querySelector('.login') ? 0 : 1)) return 'navigation';"
            "if (root.scrollWidth > root.clientWidth) return 'overflow';"
            "const table=document.querySelector('.record-scroll');"
            "if (table){table.scrollLeft=1000; if((root.clientWidth<600 && !table.scrollLeft) || "
            "document.querySelectorAll('thead th').length!==6 || document.querySelectorAll('.daily-opens li').length!==14 || "
            "!document.querySelector('.daily-opens rect[height=\\\"60\\\"]')) return 'table or bars'; table.scrollLeft=0;}"
            "if ([...document.querySelectorAll('button:not([hidden]), nav a')].some(el=>el.offsetHeight < 44)) return 'touch target';"
            "return 'ok';})()"];
        if (![check isEqualToString:@"ok"]) { NSLog(@"%@ %ld: %@", tab, (long)width, check); return NO; }
        NSString *name = nil;
        if (light && [tab isEqualToString:@"publish"]) {
            if (width == 390) name = @"后台发布-手机.png";
            if (width == 1100) name = @"后台发布-桌面.png";
        }
        if (width == 1100 && [tab isEqualToString:@"stats"] && !light) name = @"后台统计-深色.png";
        if (name && !savePreview(web, [folder stringByAppendingPathComponent:name])) return NO;
        if ([tab isEqualToString:@"publish"] || [tab isEqualToString:@"avatar"]) {
            NSString *picker = [web stringByEvaluatingJavaScriptFromString:
                @"(function(){const input=document.querySelector('.picker input'), label=document.querySelector('.picker');"
                "if(!input || !label.innerText.includes('未选择文件'))return false;"
                "const transfer=new DataTransfer();transfer.items.add(new File([new Uint8Array(2048)],'示例.png'));"
                "input.files=transfer.files;input.dispatchEvent(new Event('change'));"
                "if(!label.innerText.includes('示例.png · 2 KiB') || document.querySelector('.clear-file').offsetHeight < 44)return false;"
                "document.querySelector('.clear-file').click();return input.files.length===0 && label.innerText.includes('未选择文件');})()"];
            if (![picker isEqualToString:@"true"]) { NSLog(@"File selection failed for %@", tab); return NO; }
        }
        if ([tab isEqualToString:@"publish"]) {
            NSString *expanded = [web stringByEvaluatingJavaScriptFromString:
                @"document.querySelectorAll('summary').forEach(el=>el.click());"
                "document.querySelector('input[name=build]').offsetHeight>0 && document.querySelector('input[name=system_support]').offsetHeight>0 && "
                "document.documentElement.scrollWidth===document.documentElement.clientWidth"];
            if (![expanded isEqualToString:@"true"]) { NSLog(@"Expanded form at %ld", (long)width); return NO; }
        }
    }
    [web close];
    printf("WebKit admin %ld %s: login, publish, avatar, account, 14 days, 6 columns, select/clear file and expanded inputs passed\n",
           (long)width, light ? "light" : "dark");
    return YES;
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
                [web close];
            }
            for (NSNumber *width in @[@320, @390, @800, @1100]) {
                if (!checkConsole(url, output.stringByDeletingLastPathComponent, app.appearance, width.integerValue)) return 7;
            }
        }
    }
    return 0;
}
