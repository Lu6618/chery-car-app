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

/// 任何入口先自检：框架没载入就载一次。
/// 之前两次"不可见/不可用"都是新入口忘了 dlopen 造成的。
static void IGKEnsureLoaded(void) {
    if (NSClassFromString(@"IngeekDigitalKeyKit") == nil) {
        IGKLoadFrameworks();
    }
}

static NSArray<NSString *> *IGKPrefixes(void) {
    return @[@"Ingeek", @"VCK", @"Ares", @"IGK"];
}

NSString *IGKListClasses(void) {
    IGKEnsureLoaded();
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
    IGKEnsureLoaded();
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

#pragma mark - 崩溃前哨与分级调用

static NSString *IGKTracePath(void) {
NSString *dir = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
if (!dir) dir = NSTemporaryDirectory();
[[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
return [dir stringByAppendingPathComponent:@"dk_sdk_trace.log"];
}

void IGKTraceClear(void) {
[@"" writeToFile:IGKTracePath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static void IGKTrace(NSString *line) {
NSString *path = IGKTracePath();
NSString *old = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
NSString *stamp = [NSDateFormatter localizedStringFromDate:[NSDate date]
dateStyle:NSDateFormatterNoStyle
timeStyle:NSDateFormatterMediumStyle];
NSString *next = [old stringByAppendingFormat:@"[%@] %@\n", stamp, line];
[next writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

NSString *IGKTraceRead(void) {
return [NSString stringWithContentsOfFile:IGKTracePath() encoding:NSUTF8StringEncoding error:nil] ?: @"（没有记录）";
}

static id IGKSharedKit(void) {
    IGKEnsureLoaded();
Class c = NSClassFromString(@"IngeekDigitalKeyKit");
if (!c) return nil;
SEL sel = sel_registerName("sharedInstance");
if ([c respondsToSelector:sel]) return ((id (*)(id, SEL))objc_msgSend)((id)c, sel);
return ((id (*)(id, SEL))objc_msgSend)((id)c, sel_registerName("new"));
}

NSString *IGKStepToken(NSString *appId, NSString *mobile, NSString *usersig,
NSString *companyId, NSString *url) {
NSMutableString *log = [NSMutableString string];
IGKTraceClear();
IGKTrace(@"start");
[log appendString:IGKLoadFrameworks()];
IGKTrace(@"after dlopen");

id kit = IGKSharedKit();
IGKTrace(kit ? @"after sharedInstance=ok" : @"after sharedInstance=nil");
[log appendFormat:@"kit: %@\n", IGKDescribeObject(kit)];
if (!kit) return log;

SEL tokSel = sel_registerName("getAccessToken:mobile:usersig:companyId:url:");
BOOL has = [kit respondsToSelector:tokSel];
IGKTrace(has ? @"before getAccessToken" : @"getAccessToken 不可用");
[log appendFormat:@"respondsTo getAccessToken: %d\n", has];
if (has) {
id tok = ((id (*)(id, SEL, id, id, id, id, id))objc_msgSend)(kit, tokSel, appId, mobile, usersig, companyId, url);
IGKTrace(@"after getAccessToken");
[log appendFormat:@"getAccessToken → %@\n", IGKDescribeObject(tok)];
}
return log;
}

NSString *IGKStepQuery(NSString *vin) {
    IGKEnsureLoaded();
NSMutableString *log = [NSMutableString string];
IGKTrace(@"before StepQuery");
id kit = IGKSharedKit();
if (!kit) { [log appendString:@"kit 为 nil（先跑第 1 级）\n"]; return log; }

SEL availSel = sel_registerName("isLocalKeyAvailable:vin:");
if ([kit respondsToSelector:availSel]) {
IGKTrace(@"before isLocalKeyAvailable");
BOOL ok = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(kit, availSel, vin ?: @"", @"");
IGKTrace(@"after isLocalKeyAvailable");
[log appendFormat:@"isLocalKeyAvailable → %d\n", ok];
} else {
[log appendString:@"isLocalKeyAvailable 不可用\n"];
}

SEL qSel = sel_registerName("queryLocalKey:");
if ([kit respondsToSelector:qSel]) {
IGKTrace(@"before queryLocalKey");
id ret = ((id (*)(id, SEL, id))objc_msgSend)(kit, qSel, vin ?: @"");
IGKTrace(@"after queryLocalKey");
[log appendFormat:@"queryLocalKey → %@\n", IGKDescribeObject(ret)];
} else {
[log appendString:@"queryLocalKey 不可用\n"];
}
return log;
}

void IGKStepInit(NSString *appId, NSString *userId, NSString *mobile, NSString *usersig,
NSString *companyId, NSString *url, void (^completion)(NSString *log)) {
NSMutableString *log = [NSMutableString string];
IGKTrace(@"before StepInit");
id kit = IGKSharedKit();
if (!kit) { completion(@"kit 为 nil（先跑第 1 级）"); return; }

SEL initSel = sel_registerName("initVirtualkey:userMobileNo:usersig:session:companyID:url:success:failure:");
if (![kit respondsToSelector:initSel]) { completion(@"initVirtualkey 不可用"); return; }

__block BOOL called = NO;
((id (*)(id, SEL, id, id, id, id, id, id, id, id))objc_msgSend)(
kit, initSel, appId, mobile, usersig, userId, companyId, url,
^(id r) {
IGKTrace(@"init success callback");
if (called) return; called = YES;
[log appendFormat:@"init success → %@\n", IGKDescribeObject(r)];
completion([log copy]);
},
^(id e) {
IGKTrace(@"init failure callback");
if (called) return; called = YES;
[log appendFormat:@"init failure → %@\n", IGKDescribeObject(e)];
completion([log copy]);
});

dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
if (!called) { called = YES; IGKTrace(@"init timeout"); completion(@"12 秒无回调"); }
});
}

#pragma mark - 第 0 级体检 / 配置字典初始化

NSString *IGKStepHealth(NSString *appId, NSString *usersig) {
    IGKEnsureLoaded();
NSMutableString *log = [NSMutableString string];
IGKTraceClear();
IGKTrace(@"health start");
[log appendString:IGKLoadFrameworks()];
IGKTrace(@"health after dlopen");

id dk = IGKSharedKit();
IGKTrace(dk ? @"health dk ok" : @"health dk nil");
[log appendFormat:@"DigitalKeyKit: %@\n", IGKDescribeObject(dk)];
if (!dk) return log;

// 无参方法：几乎不可能崩，用来验证实例真的可用
SEL verSel = sel_registerName("version");
if ([dk respondsToSelector:verSel]) {
IGKTrace(@"before version");
id v = ((id (*)(id, SEL))objc_msgSend)(dk, verSel);
IGKTrace(@"after version");
[log appendFormat:@"version → %@\n", IGKDescribeObject(v)];
}

SEL viSel = sel_registerName("versionInfo");
if ([dk respondsToSelector:viSel]) {
IGKTrace(@"before versionInfo");
id v = ((id (*)(id, SEL))objc_msgSend)(dk, viSel);
IGKTrace(@"after versionInfo");
[log appendFormat:@"versionInfo → %@\n", IGKDescribeObject(v)];
}

SEL iniSel = sel_registerName("initialiezd");
if ([dk respondsToSelector:iniSel]) {
IGKTrace(@"before initialiezd");
BOOL b = ((BOOL (*)(id, SEL))objc_msgSend)(dk, iniSel);
IGKTrace(@"after initialiezd");
[log appendFormat:@"initialiezd → %d\n", b];
}

SEL hnSel = sel_registerName("hasNetwork");
if ([dk respondsToSelector:hnSel]) {
IGKTrace(@"before hasNetwork");
BOOL b = ((BOOL (*)(id, SEL))objc_msgSend)(dk, hnSel);
IGKTrace(@"after hasNetwork");
[log appendFormat:@"hasNetwork → %d\n", b];
}

// 单参：把 appId / token 先喂进去（getAccessToken 内部很可能就依赖它们）
SEL appIdSel = sel_registerName("setAppId:");
if ([dk respondsToSelector:appIdSel]) {
IGKTrace(@"before setAppId");
((void (*)(id, SEL, id))objc_msgSend)(dk, appIdSel, appId);
IGKTrace(@"after setAppId");
[log appendString:@"setAppId: ok\n"];
}

SEL tokSel = sel_registerName("updateAppToken:");
if ([dk respondsToSelector:tokSel]) {
IGKTrace(@"before updateAppToken");
((void (*)(id, SEL, id))objc_msgSend)(dk, tokSel, usersig);
IGKTrace(@"after updateAppToken");
[log appendString:@"updateAppToken: ok\n"];
}

// SecureKeyKit 的 sharedInstance 也看一眼
Class skc = NSClassFromString(@"IngeekSecureKeyKit");
if (skc) {
SEL sSel = sel_registerName("sharedInstance");
id sk = [skc respondsToSelector:sSel] ? ((id (*)(id, SEL))objc_msgSend)((id)skc, sSel) : nil;
[log appendFormat:@"SecureKeyKit: %@\n", IGKDescribeObject(sk)];
if (sk) {
SEL vSel = sel_registerName("version");
if ([sk respondsToSelector:vSel]) {
[log appendFormat:@"SecureKeyKit.version → %@\n", IGKDescribeObject(((id (*)(id, SEL))objc_msgSend)(sk, vSel))];
}
}
}
IGKTrace(@"health done");
return log;
}

void IGKStepInitWithConfig(NSDictionary *config, void (^completion)(NSString *log)) {
    IGKEnsureLoaded();
NSMutableString *log = [NSMutableString string];
IGKTrace(@"config init start");
Class skc = NSClassFromString(@"IngeekSecureKeyKit");
if (!skc) { completion(@"IngeekSecureKeyKit 不可见"); return; }
SEL sSel = sel_registerName("sharedInstance");
id sk = [skc respondsToSelector:sSel] ? ((id (*)(id, SEL))objc_msgSend)((id)skc, sSel) : nil;
if (!sk) { completion(@"SecureKeyKit.sharedInstance 为 nil"); return; }

SEL initSel = sel_registerName("initSecureKeyWithConfiguration:success:failure:");
if (![sk respondsToSelector:initSel]) { completion(@"initSecureKeyWithConfiguration 不可用"); return; }

__block BOOL called = NO;
IGKTrace(@"before initSecureKey");
((void (*)(id, SEL, id, id, id))objc_msgSend)(
sk, initSel, config,
^(id r) {
IGKTrace(@"initSecureKey success");
if (called) return; called = YES;
[log appendFormat:@"init success → %@\n", IGKDescribeObject(r)];
completion([log copy]);
},
^(id e) {
IGKTrace(@"initSecureKey failure");
if (called) return; called = YES;
[log appendFormat:@"init failure → %@\n", IGKDescribeObject(e)];
completion([log copy]);
});

dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
if (!called) { called = YES; IGKTrace(@"initSecureKey timeout"); completion(@"12 秒无回调"); }
});
}

#pragma mark - ivar 读取 / 正门初始化

static id IGKInstanceOf(NSString *className) {
    IGKEnsureLoaded();
Class cls = NSClassFromString(className);
if (!cls) return nil;
SEL sSel = sel_registerName("sharedInstance");
if ([cls respondsToSelector:sSel]) {
id obj = ((id (*)(id, SEL))objc_msgSend)((id)cls, sSel);
if (obj) return obj;
}
return ((id (*)(id, SEL))objc_msgSend)((id)cls, sel_registerName("new"));
}

NSString *IGKDumpIVars(NSString *className) {
    IGKEnsureLoaded();
NSMutableString *log = [NSMutableString string];
id obj = IGKInstanceOf(className);
if (!obj) return [NSString stringWithFormat:@"%@ 不可用\n", className];

[log appendFormat:@"=== %@ ===\n", className];
unsigned int n = 0;
Ivar *ivars = class_copyIvarList(object_getClass(obj), &n);   // 类 ivar（静态配置常放这里）
if (ivars) {
for (unsigned int i = 0; i < n; i++) {
const char *nm = ivar_getName(ivars[i]);
const char *tp = ivar_getTypeEncoding(ivars[i]);
[log appendFormat:@"  class %s : %s\n", nm ? nm : "?", tp ? tp : "?"];
}
free(ivars);
}
Class cls = [obj class];
while (cls && cls != [NSObject class]) {
n = 0;
ivars = class_copyIvarList(cls, &n);
for (unsigned int i = 0; i < n; i++) {
const char *nm = ivar_getName(ivars[i]);
const char *tp = ivar_getTypeEncoding(ivars[i]);
NSString *name = nm ? [NSString stringWithUTF8String:nm] : @"?";
NSString *type = tp ? [NSString stringWithUTF8String:tp] : @"?";
id value = @"";
if (tp && tp[0] == '@') {
@try { value = IGKDescribeObject(object_getIvar(obj, ivars[i])); }
@catch (NSException *e) { value = @"<读不到>"; }
}
[log appendFormat:@"  %s . %@ : %@ = %@\n", class_getName(cls), name, type, value];
}
if (ivars) free(ivars);
cls = class_getSuperclass(cls);
}
return log;
}

NSString *IGKInitWithConfiguration(NSDictionary *config) {
NSMutableString *log = [NSMutableString string];
IGKTraceClear();
IGKTrace(@"initWithConfiguration start");
[log appendString:IGKLoadFrameworks()];

id dk = IGKSharedKit();
if (!dk) { [log appendString:@"DigitalKeyKit 不可用\n"]; return log; }

SEL sel = sel_registerName("initWithConfiguration:");
if (![dk respondsToSelector:sel]) { [log appendString:@"initWithConfiguration: 不可用\n"]; return log; }

IGKTrace(@"before initWithConfiguration");
((void (*)(id, SEL, id))objc_msgSend)(dk, sel, config);
IGKTrace(@"after initWithConfiguration");
[log appendString:@"initWithConfiguration: 已调用\n"];

// 调完看状态
SEL iniSel = sel_registerName("initialiezd");
if ([dk respondsToSelector:iniSel]) {
BOOL b = ((BOOL (*)(id, SEL))objc_msgSend)(dk, iniSel);
[log appendFormat:@"initialiezd → %d\n", b];
}
SEL verSel = sel_registerName("versionInfo");
if ([dk respondsToSelector:verSel]) {
id v = ((id (*)(id, SEL))objc_msgSend)(dk, verSel);
[log appendFormat:@"versionInfo → %@\n", IGKDescribeObject(v)];
[log appendString:IGKDumpIVars(@"IngeekVersionInfo")];
}
IGKTrace(@"initWithConfiguration done");
return log;
}

#pragma mark - 配置对象初始化

static NSString *IGKReadBool(id obj, NSString *selName) {
SEL sel = sel_registerName([selName UTF8String]);
if (![obj respondsToSelector:sel]) return @"(无此方法)";
BOOL b = ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
return b ? @"1" : @"0";
}

NSString *IGKInitWithConfigObject(NSDictionary *fields) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
IGKTraceClear();
IGKTrace(@"configObject start");

Class cfgCls = NSClassFromString(@"IngeekConfiguration");
if (!cfgCls) { return @"IngeekConfiguration 不可见\n"; }
id cfg = ((id (*)(id, SEL))objc_msgSend)((id)((id (*)(id, SEL))objc_msgSend)((id)cfgCls, sel_registerName("alloc")),
sel_registerName("init"));
if (!cfg) { return @"IngeekConfiguration 实例化失败\n"; }

for (NSString *key in fields.allKeys) {
id value = fields[key];
if ([value isKindOfClass:[NSNull class]]) continue;
@try {
[cfg setValue:value forKey:key];
[log appendFormat:@"cfg.%@ = %@\n", key, value];
} @catch (NSException *e) {
[log appendFormat:@"cfg.%@ 设置失败：%@\n", key, e.reason];
}
}
IGKTrace(@"config filled");

id dk = IGKSharedKit();
if (!dk) { [log appendString:@"DigitalKeyKit 不可用\n"]; return log; }

SEL sel = sel_registerName("initWithConfiguration:");
if (![dk respondsToSelector:sel]) { [log appendString:@"initWithConfiguration: 不可用\n"]; return log; }

IGKTrace(@"before initWithConfiguration(object)");
@try {
((void (*)(id, SEL, id))objc_msgSend)(dk, sel, cfg);
IGKTrace(@"after initWithConfiguration(object)");
[log appendString:@"initWithConfiguration: 已调用\n"];
} @catch (NSException *e) {
IGKTrace(@"initWithConfiguration threw");
[log appendFormat:@"initWithConfiguration 抛异常：%@\n", e.reason];
}

[log appendFormat:@"initialiezd → %@\n", IGKReadBool(dk, @"initialiezd")];
[log appendFormat:@"currentUser → %@\n", IGKDescribeObject([dk valueForKey:@"currentUser"])];
[log appendFormat:@"ta → %@\n", IGKDescribeObject([dk valueForKey:@"ta"])];
return log;
}

#pragma mark - 第二阶段：installTA / initSecondStep / accessToken

NSString *IGKStepInstallTA(void) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
IGKTrace(@"before installTA");
id dk = IGKSharedKit();
if (!dk) return @"DigitalKeyKit 不可用\n";

SEL sel = sel_registerName("installTA");
if (![dk respondsToSelector:sel]) return @"installTA 不可用\n";
((void (*)(id, SEL))objc_msgSend)(dk, sel);
IGKTrace(@"after installTA");
[log appendString:@"installTA 已调用\n"];
[log appendFormat:@"initialiezd → %@\n", IGKReadBool(dk, @"initialiezd")];
[log appendFormat:@"ta → %@\n", IGKDescribeObject([dk valueForKey:@"ta"])];
return log;
}

NSString *IGKStepSecondStep(void) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
id dk = IGKSharedKit();
if (!dk) return @"DigitalKeyKit 不可用\n";

SEL sel = sel_registerName("initSecondStep:");
if (![dk respondsToSelector:sel]) return @"initSecondStep: 不可用\n";

IGKTrace(@"before initSecondStep");
@try {
((void (*)(id, SEL, id))objc_msgSend)(dk, sel, ^(id r) {
IGKTrace(@"initSecondStep callback");
});
IGKTrace(@"after initSecondStep");
[log appendString:@"initSecondStep: 已调用（带 block）\n"];
} @catch (NSException *e) {
[log appendFormat:@"initSecondStep 抛异常：%@\n", e.reason];
}
[log appendFormat:@"initialiezd → %@\n", IGKReadBool(dk, @"initialiezd")];
[log appendFormat:@"currentUser → %@\n", IGKDescribeObject([dk valueForKey:@"currentUser"])];
return log;
}

NSString *IGKStepAccessToken(NSString *appId, NSString *mobile, NSString *usersig,
NSString *companyId, NSString *url) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
id dk = IGKSharedKit();
if (!dk) return @"DigitalKeyKit 不可用\n";

SEL sel = sel_registerName("getAccessToken:mobile:usersig:companyId:url:");
if (![dk respondsToSelector:sel]) return @"getAccessToken 不可用\n";

IGKTrace(@"before getAccessToken(2)");
@try {
id tok = ((id (*)(id, SEL, id, id, id, id, id))objc_msgSend)(
dk, sel, appId ?: @"", mobile ?: @"", usersig ?: @"", companyId ?: @"", url ?: @"");
IGKTrace(@"after getAccessToken(2)");
[log appendFormat:@"getAccessToken → %@\n", IGKDescribeObject(tok)];
} @catch (NSException *e) {
[log appendFormat:@"getAccessToken 抛异常：%@\n", e.reason];
}
[log appendFormat:@"initialiezd → %@\n", IGKReadBool(dk, @"initialiezd")];
return log;
}

#pragma mark - initSecondStep 参数变体

NSString *IGKSecondStepWith(NSString *mode, NSString *deviceId) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
id dk = IGKSharedKit();
if (!dk) return @"DigitalKeyKit 不可用\n";

SEL sel = sel_registerName("initSecondStep:");
if (![dk respondsToSelector:sel]) return @"initSecondStep: 不可用\n";

id arg = nil;
if ([mode isEqualToString:@"nil"]) {
arg = nil;
} else if ([mode isEqualToString:@"deviceId"]) {
arg = deviceId ?: @"";
} else if ([mode isEqualToString:@"config"]) {
Class cfgCls = NSClassFromString(@"IngeekConfiguration");
if (cfgCls) {
id cfg = ((id (*)(id, SEL))objc_msgSend)((id)((id (*)(id, SEL))objc_msgSend)((id)cfgCls, sel_registerName("alloc")),
sel_registerName("init"));
id user = [dk valueForKey:@"currentUser"];
if (user) {
@try {
[cfg setValue:[user valueForKey:@"appId"] forKey:@"appId"];
[cfg setValue:[user valueForKey:@"appToken"] forKey:@"appToken"];
[cfg setValue:[user valueForKey:@"userId"] forKey:@"userId"];
[cfg setValue:[user valueForKey:@"mobile"] forKey:@"mobile"];
[cfg setValue:[user valueForKey:@"baseUrl"] forKey:@"baseUrl"];
[cfg setValue:[user valueForKey:@"path"] forKey:@"path"];
[cfg setValue:deviceId ?: @"" forKey:@"deviceId"];
} @catch (NSException *e) {}
}
arg = cfg;
}
}

IGKTrace([NSString stringWithFormat:@"before initSecondStep(%@)", mode]);
@try {
((void (*)(id, SEL, id))objc_msgSend)(dk, sel, arg);
IGKTrace([NSString stringWithFormat:@"after initSecondStep(%@)", mode]);
[log appendFormat:@"initSecondStep(%@) 已调用\n", mode];
} @catch (NSException *e) {
[log appendFormat:@"initSecondStep(%@) 抛异常：%@\n", mode, e.reason];
}
[log appendFormat:@"initialiezd → %@\n", IGKReadBool(dk, @"initialiezd")];
[log appendFormat:@"ta → %@\n", IGKDescribeObject([dk valueForKey:@"ta"])];
return log;
}

#pragma mark - SecureKeyKit 两条正门

void IGKSecureInit(NSDictionary *config, void (^completion)(NSString *log)) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
Class skc = NSClassFromString(@"IngeekSecureKeyKit");
if (!skc) { completion(@"IngeekSecureKeyKit 不可见"); return; }
SEL sSel = sel_registerName("sharedInstance");
id sk = [skc respondsToSelector:sSel] ? ((id (*)(id, SEL))objc_msgSend)((id)skc, sSel) : nil;
if (!sk) { completion(@"SecureKeyKit 为 nil"); return; }

SEL sel = sel_registerName("initSecureKeyWithConfiguration:success:failure:");
if (![sk respondsToSelector:sel]) { completion(@"initSecureKeyWithConfiguration 不可用"); return; }

__block BOOL called = NO;
IGKTrace(@"before secureInit");
@try {
((void (*)(id, SEL, id, id, id))objc_msgSend)(sk, sel, config,
^(id r) {
IGKTrace(@"secureInit success");
if (called) return; called = YES;
[log appendFormat:@"secureInit success → %@\n", IGKDescribeObject(r)];
completion([log copy]);
},
^(id e) {
IGKTrace(@"secureInit failure");
if (called) return; called = YES;
[log appendFormat:@"secureInit failure → %@\n", IGKDescribeObject(e)];
completion([log copy]);
});
IGKTrace(@"after secureInit call");
} @catch (NSException *e) {
[log appendFormat:@"secureInit 抛异常：%@\n", e.reason];
completion([log copy]);
return;
}
dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
if (!called) { called = YES; [log appendString:@"12 秒无回调\n"]; completion([log copy]); }
});
}

void IGKSecureInitVirtualkey(NSString *appId, NSString *mobile, NSString *usersig,
NSString *session, NSString *companyId, NSString *url,
void (^completion)(NSString *log)) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
Class skc = NSClassFromString(@"IngeekSecureKeyKit");
if (!skc) { completion(@"IngeekSecureKeyKit 不可见"); return; }
SEL sSel = sel_registerName("sharedInstance");
id sk = [skc respondsToSelector:sSel] ? ((id (*)(id, SEL))objc_msgSend)((id)skc, sSel) : nil;
if (!sk) { completion(@"SecureKeyKit 为 nil"); return; }

SEL sel = sel_registerName("initVirtualkey:userMobileNo:usersig:session:companyID:url:success:failure:");
if (![sk respondsToSelector:sel]) { completion(@"SecureKeyKit.initVirtualkey 不可用"); return; }

__block BOOL called = NO;
IGKTrace(@"before secureInitVirtualkey");
@try {
((void (*)(id, SEL, id, id, id, id, id, id, id, id))objc_msgSend)(
sk, sel, appId, mobile, usersig, session, companyId, url,
^(id r) {
IGKTrace(@"secureInitVirtualkey success");
if (called) return; called = YES;
[log appendFormat:@"init success → %@\n", IGKDescribeObject(r)];
completion([log copy]);
},
^(id e) {
IGKTrace(@"secureInitVirtualkey failure");
if (called) return; called = YES;
[log appendFormat:@"init failure → %@\n", IGKDescribeObject(e)];
completion([log copy]);
});
IGKTrace(@"after secureInitVirtualkey call");
} @catch (NSException *e) {
[log appendFormat:@"initVirtualkey 抛异常：%@\n", e.reason];
completion([log copy]);
return;
}
dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
if (!called) { called = YES; [log appendString:@"12 秒无回调\n"]; completion([log copy]); }
});
}

#pragma mark - 大写键补写

NSString *IGKPatchCaps(NSDictionary *fields) {
NSMutableString *log = [NSMutableString string];
IGKEnsureLoaded();
id dk = IGKSharedKit();
if (!dk) return @"DigitalKeyKit 不可用\n";

id user = [dk valueForKey:@"currentUser"];
[log appendFormat:@"currentUser: %@\n", IGKDescribeObject(user)];

NSDictionary *aliases = @{
@"appId": @"AppId", @"appToken": @"AppToken", @"userId": @"UserId",
@"mobile": @"Mobile", @"baseUrl": @"BaseUrl", @"path": @"Path",
@"session": @"Session", @"companyId": @"CompanyId", @"deviceId": @"DeviceId",
};

for (NSString *target in @[@"currentUser"]) {
id obj = [dk valueForKey:target];
if (!obj) { [log appendFormat:@"%@ 为 nil，跳过\n", target]; continue; }
for (NSString *lower in fields.allKeys) {
NSString *upper = aliases[lower];
if (!upper) continue;
id v = fields[lower];
@try {
[obj setValue:v forKey:upper];
[log appendFormat:@"%@.%@ = %@  ✅\n", target, upper, v];
} @catch (NSException *e) {
[log appendFormat:@"%@.%@ 失败：%@\n", target, upper, e.reason];
}
}
[log appendFormat:@"补后 %@ → %@\n", target, IGKDescribeObject(obj)];
}
[log appendFormat:@"initialiezd → %@\n", IGKReadBool(dk, @"initialiezd")];
return log;
}
