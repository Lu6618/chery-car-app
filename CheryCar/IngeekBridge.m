#import "IngeekBridge.h"
#import <objc/runtime.h>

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
