#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

static BOOL waitForPage(WebView *web, NSString *expression) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4];
    do {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        if ([[web stringByEvaluatingJavaScriptFromString:expression] isEqualToString:@"complete"]) return YES;
    } while (deadline.timeIntervalSinceNow > 0);
    return NO;
}

static BOOL loadPage(WebView *web, NSURLRequest *request, NSString *expression) {
    [web.mainFrame loadRequest:request];
    return waitForPage(web, expression);
}

static BOOL savePreview(WebView *web, NSString *output) {
    NSBitmapImageRep *rep = [web bitmapImageRepForCachingDisplayInRect:web.bounds];
    [web cacheDisplayInRect:web.bounds toBitmapImageRep:rep];
    return [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:output atomically:YES];
}

static BOOL checkPolicy(WebView *web) {
    NSString *result = [web stringByEvaluatingJavaScriptFromString:
        @"(function(){const form=document.querySelector('.publish-grid'), policy=form.querySelector('.policy');"
        "const [optional, required]=policy.querySelectorAll('input[type=radio]'), box=form.elements.confirm_required;"
        "const action=policy.querySelector('button'), impact=policy.querySelector('#impact'), build=form.elements.build;"
        "const label=()=>action.innerText.trim(), target=build.value;"
        "const optionalBorder=getComputedStyle(optional.parentElement).borderTopColor;"
        "if(!optional.checked || impact.offsetHeight || box.offsetHeight || label()!=='发布到更新站') return 'optional';"
        "required.click();"
        "if(!impact.offsetHeight || !impact.innerText.includes('构建 '+target) || !box.offsetHeight || !box.required || "
        "box.checkValidity() || label()!=='发布并要求更新' || getComputedStyle(required.parentElement).borderTopColor===optionalBorder) return 'mandatory';"
        "box.click();if(!box.checkValidity())return 'confirmation';"
        "build.value='800';build.dispatchEvent(new Event('input'));"
        "if(box.checked || !impact.innerText.includes('构建 800'))return 'changed build';"
        "policy.dataset.requiredBuild=target;build.value=target;build.dispatchEvent(new Event('input'));"
        "if(!box.disabled || box.offsetHeight)return 'existing policy';"
        "const transfer=new DataTransfer();transfer.items.add(new File(['sample'],'new.tipa'));"
        "form.elements.package.files=transfer.files;form.elements.package.dispatchEvent(new Event('change'));"
        "if(!action.disabled || !box.disabled || impact.innerText.includes('构建 '+target)) return 'pending package';"
        "form.querySelector('.clear-file').click();"
        "if(action.disabled || box.checked || !box.disabled || !impact.innerText.includes('构建 '+target))return 'cleared file';"
        "policy.dataset.requiredBuild='';optional.click();"
        "if(!box.disabled || box.offsetHeight || label()!=='发布到更新站')return 'optional again';"
        "required.click();box.click();optional.click();required.click();"
        "if(box.checked || !box.required || document.documentElement.scrollWidth>document.documentElement.clientWidth)return 'mode reset';"
        "return 'ok';})()"];
    if (![result isEqualToString:@"ok"]) { NSLog(@"Policy: %@", result); return NO; }
    return YES;
}

static BOOL checkUploadPreview(WebView *web, NSString *preview) {
    NSString *select = [NSString stringWithFormat:
        @"(function(){const form=document.querySelector('.publish-grid'), input=form.elements.package;"
        "const bytes=Uint8Array.from(atob('%@'),ch=>ch.charCodeAt(0)), transfer=new DataTransfer();"
        "transfer.items.add(new File([bytes],'preview.tipa'));input.files=transfer.files;"
        "form.elements.confirm_required.click();input.dispatchEvent(new Event('change'));"
        "return !form.elements.confirm_required.checked && form.querySelector('.action').disabled;})()",
        NSProcessInfo.processInfo.environment[@"IK_LAYOUT_PACKAGE"]];
    if (![[web stringByEvaluatingJavaScriptFromString:select] isEqualToString:@"true"]) return NO;
    if (!waitForPage(web, @"!document.querySelector('.action').disabled && document.readyState")) return NO;
    if (preview && !savePreview(web, preview)) return NO;
    NSString *result = [web stringByEvaluatingJavaScriptFromString:
        @"(function(){const form=document.querySelector('.publish-grid'), box=form.elements.confirm_required;"
        "if(!box.required || box.checked || !document.querySelector('#impact').innerText.includes('构建 113'))return false;"
        "const detail=form.querySelector('.inspection'), notes=form.elements.notes;"
        "if(form.elements.version.value!=='0.8.0' || form.elements.build.value!=='113' || !form.elements.version.readOnly || notes.value || !notes.required || !detail.innerText.includes('0.8.0') || "
        "!detail.innerText.includes('download.php?file=') || form.elements.reviewed_sha.value.length!==64)return false;"
        "form.elements.mode[0].click();if(notes.value || form.querySelector('.action').disabled)return false;"
        "notes.value='我的新稿';form.elements.mode[1].click();"
        "box.click();const fields=new FormData(form);form.querySelector('.clear-file').click();"
        "return fields.get('reviewed_build')==='113' && fields.get('confirm_required')==='1' && "
        "notes.value==='我的新稿' && !box.checked && !new FormData(form).has('reviewed_build');})()"];
    return [result isEqualToString:@"true"];
}

static BOOL checkConsole(NSURL *url, NSString *folder, NSAppearance *appearance, NSInteger width) {
    BOOL light = [appearance.name isEqual:NSAppearanceNameAqua];
    NSDictionary *fields = @{@"login": @".login input[type=password]", @"publish": @"input[name=package]",
                             @"access": @"input[name=enabled]", @"plugins": @"input[name=deb]", @"publish&view=manage": @"input[name=confirm_withdraw]",
                             @"stats": @".record-scroll table", @"avatar": @"input[name=avatar_url]", @"account": @".signout"};
    WebView *web = [[WebView alloc] initWithFrame:NSMakeRect(0, 0, width, width < 600 ? 1100 : 844)
                                          frameName:nil groupName:nil];
    web.appearance = appearance;
    web.preferences.privateBrowsingEnabled = YES;
    for (NSString *tab in @[@"login", @"publish", @"publish&view=manage", @"access", @"plugins", @"avatar", @"stats", @"account"]) {
        BOOL login = [tab isEqualToString:@"login"];
        NSString *page = [@"admin.php?tab=" stringByAppendingString:tab];
        NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:page relativeToURL:url]];
        NSString *ready = [NSString stringWithFormat:@"document.querySelector('%@') && document.readyState", fields[tab]];
        if (!loadPage(web, request, ready)) { NSLog(@"Failed to load %@", tab); return NO; }
        NSString *check = [web stringByEvaluatingJavaScriptFromString:
            @"(function(){const root=document.documentElement, nav=document.querySelectorAll('nav [aria-current=page]');"
            "if (nav.length !== (document.querySelector('.login') ? 0 : 1)) return 'navigation';"
            "const tabs=[...document.querySelectorAll('nav a')];"
            "if(nav.length && root.clientWidth<540 && (tabs.map(a=>a.innerText.trim()).join('/')!=='发布/插件/授权/统计/关于/账号' || "
            "tabs.some(a=>a.offsetWidth<44 || a.getBoundingClientRect().right>root.clientWidth))) return 'mobile tabs';"
            "if (root.scrollWidth > root.clientWidth) return 'overflow';"
            "const online=document.querySelectorAll('.links code');"
            "if (online.length && (online.length!==2 || !online[1].textContent.includes('download.php?file=') || online[0].textContent!=='https://sq.momowa.cn/' || document.querySelectorAll('.copy-url:not([hidden])').length!==2)) return 'online link';"
            "if (document.querySelector('.portrait') && !document.querySelector('#content textarea[name=announcement]'))return 'about';"
            "const table=document.querySelector('.record-scroll');"
            "if (table){table.scrollLeft=1000; if((root.clientWidth<600 && !table.scrollLeft) || "
            "document.querySelectorAll('thead th').length!==6 || document.querySelectorAll('.daily-opens li').length!==14 || "
            "!document.querySelector('.daily-opens rect[height=\\\"60\\\"]')) return 'table or bars'; table.scrollLeft=0;}"
            "if ([...document.querySelectorAll('button:not([hidden]), nav a')].some(el=>el.getClientRects().length && el.offsetHeight < 44)) return 'touch target';"
            "return 'ok';})()"];
        if (![check isEqualToString:@"ok"]) { NSLog(@"%@ %ld: %@", tab, (long)width, check); return NO; }
        if (login) {
            NSData *password = [NSProcessInfo.processInfo.environment[@"IK_LAYOUT_PASSWORD"] dataUsingEncoding:NSUTF8StringEncoding];
            [web stringByEvaluatingJavaScriptFromString:[NSString stringWithFormat:
                @"document.querySelector('input[type=password]').value=atob('%@');document.querySelector('form').submit()",
                [password base64EncodedStringWithOptions:0]]];
            if (!waitForPage(web, @"document.querySelector('.publish-grid') && document.readyState")) {
                NSLog(@"Browser login failed"); return NO;
            }
        }
        NSString *name = nil;
        if (light && width == 390 && [tab isEqualToString:@"publish&view=manage"]) name = @"编辑与撤回.png";
        if (light && width == 390 && [tab isEqualToString:@"access"]) name = @"授权管理.png";
        if (light && width == 390 && [tab isEqualToString:@"plugins"]) {
            [web stringByEvaluatingJavaScriptFromString:@"document.querySelector('a[href*=netease]').closest('details').open=true"];
            name = @"插件更新.png";
        }
        if (light && [tab isEqualToString:@"publish"]) {
            if (width == 390) name = @"后台发布-手机.png";
            if (width == 1100) name = @"后台发布-桌面.png";
        }
        if (width == 1100 && [tab isEqualToString:@"stats"] && !light) name = @"后台统计-深色.png";
        if (light && [tab isEqualToString:@"avatar"] && width == 390) name = @"后台关于-手机.png";
        if (name) {
            [web setFrameSize:NSMakeSize(width, MAX(web.bounds.size.height, [[web stringByEvaluatingJavaScriptFromString:@"document.documentElement.scrollHeight"] doubleValue]))];
            if (!savePreview(web, [folder stringByAppendingPathComponent:name])) return NO;
        }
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
            if (!checkPolicy(web)) return NO;
            if (light && width == 390) {
                [web setFrameSize:NSMakeSize(width, 1440)];
                if (!savePreview(web, [folder stringByAppendingPathComponent:@"必须更新-手机.png"])) return NO;
            }
            NSString *preview = !light && width == 1100 ? [folder stringByAppendingPathComponent:@"必须更新-深色.png"] : nil;
            if (!checkUploadPreview(web, preview)) { NSLog(@"Build 113 upload preview failed at %ld", (long)width); return NO; }
            NSString *expanded = [web stringByEvaluatingJavaScriptFromString:
                @"document.querySelectorAll('summary').forEach(el=>el.click());"
                "document.querySelector('input[name=build]').offsetHeight>0 && document.querySelector('input[name=system_support]').offsetHeight>0 && "
                "document.documentElement.scrollWidth===document.documentElement.clientWidth"];
            if (![expanded isEqualToString:@"true"]) { NSLog(@"Expanded form at %ld", (long)width); return NO; }
        }
    }
    [web stringByEvaluatingJavaScriptFromString:@"document.querySelector('.signout').click()"];
    if (!waitForPage(web, @"document.querySelector('.login') && document.readyState")) return NO;
    [web close];
    printf("WebKit admin %ld %s: browser login, navigation, 8 pages, mandatory warning, package build 113, confirmation reset and expanded inputs passed\n",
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
                WebView *web = [[WebView alloc] initWithFrame:NSMakeRect(0, 0, width.doubleValue, width.intValue < 700 ? 1460 : 1180)
                                                  frameName:nil groupName:nil];
                web.appearance = app.appearance;
                web.preferences.privateBrowsingEnabled = YES;
                if (!loadPage(web, [NSURLRequest requestWithURL:url], @"document.querySelector('.action') && document.readyState")) return 3;
                NSString *json = [web stringByEvaluatingJavaScriptFromString:
                    @"JSON.stringify((function(){"
                    "const link=document.querySelector('main a.action'), box=link.getBoundingClientRect(), root=document.documentElement;"
                    "const phrases=[...document.querySelectorAll('.device-support .keep, .install-steps .keep')];"
                    "const intact=phrases.some(el=>el.innerText==='iPhone 14 Pro') && phrases.some(el=>el.innerText.includes('「安装」')) && "
                    "phrases.every(el=>el.getBoundingClientRect().height<=parseFloat(getComputedStyle(el).lineHeight)+2);"
                    "return {width:root.clientWidth,scroll:root.scrollWidth,height:box.height,bottom:box.bottom,"
                    "intact:intact,"
                    "plugin:document.querySelector('#plugins a.plugin-download[href=\"plugin.php?id=qqmusic\"]').offsetHeight,"
                    "netease:document.querySelector('#plugins a.plugin-download[href=\"plugin.php?id=netease\"]').offsetHeight,"
                    "pluginBottom:document.querySelector('.plugin-download').getBoundingClientRect().bottom,"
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
                    [m[@"buttons"] intValue] != 1 || [m[@"plugin"] intValue] < 44 || [m[@"netease"] intValue] < 44 || [m[@"pluginBottom"] intValue] > 700 ||
                    ![m[@"image"] boolValue] || [m[@"admin"] boolValue] ||
                    [m[@"steps"] intValue] != 3 || ![m[@"intact"] boolValue] || ![m[@"date"] boolValue] || [m[@"size"] intValue] <= 0 ||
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
