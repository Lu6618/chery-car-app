#import "IngeekBridge.h"
#import <objc/runtime.h>
#import <objc/message.h>

#import <dlfcn.h>

static void *gAresHandle = NULL;
static void *gDkHandle = NULL;

NSString *IGKLoadFrameworks(void) {
    NSMutableString *log = [NSMutableString string];
    NSString *dir = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"Frameworks"];

    NSString *aresPath = [dir stringByAppendingPathComponent:@"Ares.framework/Ares"];
    NSString *dkPath = [dir stringByAppendingPathComponent:@"IngeekDK.framework/IngeekDK"];

    NSFileManager *fm = [NSFileManager defaultManager];
    [log appendFormat:@"资源目录: %@\n", dir];
    [log appendFormat:@"Ares 存在: %@\n", [fm fileExistsAtPath:aresPath] ? @"是" : @"否"];
    [log appendFormat:@"IngeekDK 存在: %@\n", [fm fileExistsAtPath:dkPath] ? @"是" : @"否"];

    if (!gAresHandle) {
        gAresHandle = dlopen([aresPath fileSystemRepresentation], RTLD_NOW | RTLD_GLOBAL);
        const char *e = dlerror();
        [log appendFormat:@"dlopen(Ares): %@%@\n", gAresHandle ? @"成功" : @"失败", e ? [NSString stringWithUTF8String:e] : @""];
    } else {
        [log appendString:@"dlopen(Ares): 已载入\n"];
    }
    if (!gDkHandle) {
        gDkHandle = dlopen([dkPath fileSystemRepresentation], RTLD_NOW | RTLD_GLOBAL);
        const char *e = dlerror();
        [log appendFormat:@"dlopen(IngeekDK): %@%@\n", gDkHandle ? @"成功" : @"失败", e ? [NSString stringWithUTF8String:e] : @""];
    } else {
        [log appendString:@"dlopen(IngeekDK): 已载入\n"];
    }
    [log appendFormat:@"类可见: %@\n", NSClassFromString(@"IngeekDigitalKeyKit") ? @"是" : @"否"];
    return log;
}

static NSArray<NSString *> *IGKPrefixes(void) {
    return @[@"Ingeek", @"VCK", @"Ares", @"IGK"];
}

NSString *IGKListClasses(void) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return @"（运行时里没有类）";
    Class *classes = (Class *)malloc(sizeof(Class) * (NSUInteger)count);
    if (!classes) return @"（内存不足）";
    count = objc_getClassList(classes, count);

    NSArray<NSString *> *prefixes = IGKPrefixes();
    NSMutableArray<NSString *> *hit = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        const char *name = class_getName(classes[i]);
        if (!name) continue;
        NSString *n = [NSString stringWithUTF8String:name];
        for (NSString *p in prefixes) {
            if ([n hasPrefix:p]) { [hit addObject:n]; break; }
        }
    }
    free(classes);
    [hit sortUsingSelector:@selector(compare:)];
    if (hit.count == 0) return @"（没找到厂商类：framework 可能没链进来）";
    return [hit componentsJoinedByString:@"\n"];
}

NSString *IGKDumpClass(NSString *className) {
    Class cls = NSClassFromString(className);
    if (!cls) return [NSString stringWithFormat:@"=== %@ ===\n（类不存在）\n", className];

    NSMutableString *out = [NSMutableString stringWithFormat:@"=== %@ ===\n", className];

    unsigned int n = 0;
    Method *methods = class_copyMethodList(cls, &n);
    if (methods) {
        [out appendFormat:@"实例方法 %u 个：\n", n];
        for (unsigned int i = 0; i < n; i++) {
            SEL sel = method_getName(methods[i]);
            const char *types = method_getTypeEncoding(methods[i]);
            [out appendFormat:@"  - %@  %s\n", NSStringFromSelector(sel), types ? types : "?"];
        }
        free(methods);
    }

    Class meta = object_getClass(cls);
    methods = class_copyMethodList(meta, &n);
    if (methods) {
        [out appendFormat:@"类方法 %u 个：\n", n];
        for (unsigned int i = 0; i < n; i++) {
            SEL sel = method_getName(methods[i]);
            const char *types = method_getTypeEncoding(methods[i]);
            [out appendFormat:@"  + %@  %s\n", NSStringFromSelector(sel), types ? types : "?"];
        }
        free(methods);
    }
    [out appendString:@"\n"];
    return out;
}

NSString *IGKDumpAll(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendString:@"---- 运行时可见的厂商类 ----\n"];
    [out appendString:IGKListClasses()];
    [out appendString:@"\n\n"];
    NSArray<NSString *> *targets = @[
        @"IngeekDigitalKeyKit", @"IngeekSecureKeyKit",
        @"IngeekCertificateManager", @"IngeekKey", @"VCKParser"
    ];
    for (NSString *t in targets) {
        [out appendString:IGKDumpClass(t)];
    }
    return out;
}

#pragma mark - 初始化 + 取本地钥匙

static NSString *IGKDescribeObject(id obj) {
if (!obj) return @"(nil)";
if ([obj isKindOfClass:[NSString class]]) return obj;
if ([obj isKindOfClass:[NSDictionary class]] || [obj isKindOfClass:[NSArray class]]) {
return [obj description];
}
return [NSString stringWithFormat:@"<%@ %p> %@", NSStringFromClass([obj class]), obj, [obj description]];
}

void IGKProvision(NSString *appId, NSString *userId, NSString *mobile, NSString *usersig,
NSString *companyId, NSString *url, NSString *vin,
void (^completion)(NSString *log)) {
NSMutableString *log = [NSMutableString string];
void (^finish)(void) = ^{
NSString *text = [log copy];
dispatch_async(dispatch_get_main_queue(), ^{ completion(text); });
};

dispatch_async(dispatch_get_main_queue(), ^{
        // 先确保框架载入：直接点「SDK 领料」时可能从没点过「SDK 接口」，那时 dlopen 还没发生
        [log appendString:IGKLoadFrameworks()];
        [log appendString:@"\n"];
Class c = NSClassFromString(@"IngeekDigitalKeyKit");
if (!c) { [log appendString:@"IngeekDigitalKeyKit 不可见\n"]; finish(); return; }
SEL sharedSel = sel_registerName("sharedInstance");
id kit = [c respondsToSelector:sharedSel]
? ((id (*)(id, SEL))objc_msgSend)((id)c, sharedSel)
: ((id (*)(id, SEL))objc_msgSend)((id)c, sel_registerName("new"));
if (!kit) { [log appendString:@"sharedInstance 返回 nil\n"]; finish(); return; }
[log appendFormat:@"kit: %@\n", IGKDescribeObject(kit)];

// ① 先探 getAccessToken:mobile:usersig:companyId:url:（全对象参数，最安全）
SEL tokSel = sel_registerName("getAccessToken:mobile:usersig:companyId:url:");
if ([kit respondsToSelector:tokSel]) {
id tok = ((id (*)(id, SEL, id, id, id, id, id))objc_msgSend)(
kit, tokSel, appId, mobile, usersig, companyId, url);
[log appendFormat:@"getAccessToken → %@\n", IGKDescribeObject(tok)];
} else {
[log appendString:@"getAccessToken 不可用（该方法不在可见列表里）\n"];
}

// ② 初始化：initVirtualkey:userMobileNo:usersig:session:companyID:url:success:failure:
SEL initSel = sel_registerName("initVirtualkey:userMobileNo:usersig:session:companyID:url:success:failure:");
if (![kit respondsToSelector:initSel]) {
[log appendString:@"initVirtualkey 不可用\n"];
finish();
return;
}

__block BOOL called = NO;
void (^onSuccess)(id) = ^(id result) {
if (called) return;
called = YES;
[log appendFormat:@"init success → %@\n", IGKDescribeObject(result)];

// ③ 初始化成功：查本地钥匙
SEL availSel = sel_registerName("isLocalKeyAvailable:vin:");
if ([kit respondsToSelector:availSel]) {
BOOL ok = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(kit, availSel, appId, vin ?: @"");
[log appendFormat:@"isLocalKeyAvailable:vin: → %d\n", ok];
}

SEL qSel = sel_registerName("queryLocalKey:");
if ([kit respondsToSelector:qSel]) {
id ret = ((id (*)(id, SEL, id))objc_msgSend)(kit, qSel, ^(id key) {
[log appendFormat:@"queryLocalKey(cb) → %@\n", IGKDescribeObject(key)];
});
[log appendFormat:@"queryLocalKey(ret) → %@\n", IGKDescribeObject(ret)];
}

SEL ownedSel = sel_registerName("getOwnedSecureKeys:success:failure:");
if ([kit respondsToSelector:ownedSel]) {
((void (*)(id, SEL, id, id, id))objc_msgSend)(kit, ownedSel, nil,
^(id r) { [log appendFormat:@"getOwnedSecureKeys → %@\n", IGKDescribeObject(r)]; },
^(id e) { [log appendFormat:@"getOwnedSecureKeys 失败 → %@\n", IGKDescribeObject(e)]; });
}
// 给回调留点时间把材料吐出来
dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)), dispatch_get_main_queue(), finish);
};
void (^onFailure)(id) = ^(id error) {
if (called) return;
called = YES;
[log appendFormat:@"init failure → %@\n", IGKDescribeObject(error)];
finish();
};

((void (*)(id, SEL, id, id, id, id, id, id, id, id))objc_msgSend)(
kit, initSel, appId, mobile, usersig, userId, companyId, url, onSuccess, onFailure);

dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
if (!called) {
called = YES;
[log appendString:@"12 秒内没有回调（参数可能不被接受）\n"];
finish();
}
});
});
}
