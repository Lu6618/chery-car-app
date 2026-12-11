// BLECapture.m
// CoreBluetooth traffic logger dylib. Inject into the target app; it hooks
// every BLE write / notification / connection event (no characteristic
// filtering) and appends lines to Documents/ble_capture.log:
//   yyyy-MM-dd HH:mm:ss.SSS | DIRECTION | UUID | length | hex | extra
// On peripheral disconnect and on app backgrounding the whole log is copied
// to the pasteboard, so it can be pasted out without container access.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <objc/runtime.h>

static NSLock *gLock;
static NSString *gLogPath;
static NSDateFormatter *gFmt;
static char kBCPeripheralProxyKey;
static char kBCCentralProxyKey;

static NSString *BCHex(NSData *data) {
    if (!data) return @"(null)";
    const unsigned char *b = (const unsigned char *)data.bytes;
    NSMutableString *s = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger i = 0; i < data.length; i++) [s appendFormat:@"%02x", b[i]];
    return s;
}

static void BCLog(NSString *line) {
    [gLock lock];
    NSString *ts = [gFmt stringFromDate:[NSDate date]];
    NSString *full = [NSString stringWithFormat:@"%@ | %@\n", ts, line];
    NSLog(@"[BLECapture] %@", line);
    if (![[NSFileManager defaultManager] fileExistsAtPath:gLogPath]) {
        [[NSFileManager defaultManager] createFileAtPath:gLogPath contents:nil attributes:nil];
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:gLogPath];
    [fh seekToEndOfFile];
    [fh writeData:[full dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
    [gLock unlock];
}

static NSString *BCErr(NSError *e) {
    if (!e) return @"ok";
    return [NSString stringWithFormat:@"ERR %@ code=%ld", e.domain, (long)e.code];
}

static NSString *BCProps(CBCharacteristicProperties p) {
    NSMutableArray *f = [NSMutableArray array];
    if (p & CBCharacteristicPropertyRead) [f addObject:@"read"];
    if (p & CBCharacteristicPropertyWrite) [f addObject:@"write"];
    if (p & CBCharacteristicPropertyWriteWithoutResponse) [f addObject:@"writeNoRsp"];
    if (p & CBCharacteristicPropertyNotify) [f addObject:@"notify"];
    if (p & CBCharacteristicPropertyIndicate) [f addObject:@"indicate"];
    return [f componentsJoinedByString:@","];
}

static void BCCopyLog(NSString *reason, BOOL showAlert) {
    NSString *content = [NSString stringWithContentsOfFile:gLogPath
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
    if (!content.length) return;
    NSUInteger lines = [content componentsSeparatedByString:@"\n"].count;
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIPasteboard generalPasteboard].string = content;
        BCLog([NSString stringWithFormat:@"EVENT | log copied to pasteboard (%@, %lu lines)",
               reason, (unsigned long)lines]);
        if (!showAlert) return;
        if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
        UIWindow *win = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                    if (w.isKeyWindow) { win = w; break; }
                }
            }
            if (win) break;
        }
        UIViewController *vc = win.rootViewController;
        while (vc.presentedViewController) vc = vc.presentedViewController;
        if (!vc) return;
        UIAlertController *alert =
            [UIAlertController alertControllerWithTitle:@"BLECapture"
                                                message:[NSString stringWithFormat:@"蓝牙日志已复制到剪贴板（%lu 行）",
                                                         (unsigned long)lines]
                                         preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [vc presentViewController:alert animated:YES completion:nil];
    });
}

#pragma mark - Peripheral delegate proxy

@interface BCPeripheralProxy : NSObject <CBPeripheralDelegate>
@property (nonatomic, weak) id<CBPeripheralDelegate> real;
@end

@implementation BCPeripheralProxy

- (BOOL)respondsToSelector:(SEL)aSelector {
    if ([super respondsToSelector:aSelector]) return YES;
    return [self.real respondsToSelector:aSelector];
}

- (id)forwardingTargetForSelector:(SEL)aSelector {
    if ([self.real respondsToSelector:aSelector]) return self.real;
    return [super forwardingTargetForSelector:aSelector];
}

- (void)peripheral:(CBPeripheral *)peripheral
    didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic
                              error:(NSError *)error {
    BCLog([NSString stringWithFormat:@"NOTIFY | %@ | %lu | %@ | %@",
           characteristic.UUID.UUIDString,
           (unsigned long)characteristic.value.length,
           BCHex(characteristic.value), BCErr(error)]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real peripheral:peripheral
            didUpdateValueForCharacteristic:characteristic
                                      error:error];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
    didWriteValueForCharacteristic:(CBCharacteristic *)characteristic
                             error:(NSError *)error {
    BCLog([NSString stringWithFormat:@"WRITE-RSP | %@ | %@",
           characteristic.UUID.UUIDString, BCErr(error)]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real peripheral:peripheral
            didWriteValueForCharacteristic:characteristic
                                     error:error];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    NSMutableArray *uuids = [NSMutableArray array];
    for (CBService *s in peripheral.services) [uuids addObject:s.UUID.UUIDString];
    BCLog([NSString stringWithFormat:@"SERVICES | %@ | %@",
           [uuids componentsJoinedByString:@","], BCErr(error)]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real peripheral:peripheral didDiscoverServices:error];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
    didDiscoverCharacteristicsForService:(CBService *)service
                                   error:(NSError *)error {
    NSMutableArray *parts = [NSMutableArray array];
    for (CBCharacteristic *c in service.characteristics) {
        [parts addObject:[NSString stringWithFormat:@"%@(%@)",
                          c.UUID.UUIDString, BCProps(c.properties)]];
    }
    BCLog([NSString stringWithFormat:@"CHARS | %@ | %@ | %@",
           service.UUID.UUIDString,
           [parts componentsJoinedByString:@","], BCErr(error)]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real peripheral:peripheral
            didDiscoverCharacteristicsForService:service
                                           error:error];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
    didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic
                                          error:(NSError *)error {
    BCLog([NSString stringWithFormat:@"NOTIFY-STATE | %@ | %@ | %@",
           characteristic.UUID.UUIDString,
           characteristic.isNotifying ? @"on" : @"off", BCErr(error)]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real peripheral:peripheral
            didUpdateNotificationStateForCharacteristic:characteristic
                                                  error:error];
    }
}

- (void)peripheral:(CBPeripheral *)peripheral
    didModifyServices:(NSArray<CBService *> *)invalidatedServices {
    NSMutableArray *uuids = [NSMutableArray array];
    for (CBService *s in invalidatedServices) [uuids addObject:s.UUID.UUIDString];
    BCLog([NSString stringWithFormat:@"SERVICES-MODIFIED | %@",
           [uuids componentsJoinedByString:@","]]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real peripheral:peripheral didModifyServices:invalidatedServices];
    }
}

@end

#pragma mark - Central delegate proxy

@interface BCCentralProxy : NSObject <CBCentralManagerDelegate>
@property (nonatomic, weak) id<CBCentralManagerDelegate> real;
@end

@implementation BCCentralProxy

- (BOOL)respondsToSelector:(SEL)aSelector {
    if ([super respondsToSelector:aSelector]) return YES;
    return [self.real respondsToSelector:aSelector];
}

- (id)forwardingTargetForSelector:(SEL)aSelector {
    if ([self.real respondsToSelector:aSelector]) return self.real;
    return [super forwardingTargetForSelector:aSelector];
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    BCLog([NSString stringWithFormat:@"CENTRAL-STATE | %ld", (long)central.state]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real centralManagerDidUpdateState:central];
    }
}

- (void)centralManager:(CBCentralManager *)central
    didDiscoverPeripheral:(CBPeripheral *)peripheral
        advertisementData:(NSDictionary<NSString *, id> *)advertisementData
                     RSSI:(NSNumber *)RSSI {
    NSString *name = peripheral.name ?: @"";
    if ([name hasPrefix:@"CHR"]) {
        BCLog([NSString stringWithFormat:@"ADV | %@ | %@ | RSSI %@ | %@",
               name, peripheral.identifier.UUIDString, RSSI, advertisementData]);
    } else {
        BCLog([NSString stringWithFormat:@"ADV | %@ | %@ | RSSI %@",
               name, peripheral.identifier.UUIDString, RSSI]);
    }
    if ([self.real respondsToSelector:_cmd]) {
        [self.real centralManager:central
            didDiscoverPeripheral:peripheral
                advertisementData:advertisementData
                             RSSI:RSSI];
    }
}

- (void)centralManager:(CBCentralManager *)central
    didConnectPeripheral:(CBPeripheral *)peripheral {
    NSUInteger mtuRsp =
        [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithResponse];
    NSUInteger mtuNoRsp =
        [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse];
    BCLog([NSString stringWithFormat:@"CONNECTED | %@ | %@ | maxWrite withRsp=%lu withoutRsp=%lu",
           peripheral.name ?: @"", peripheral.identifier.UUIDString,
           (unsigned long)mtuRsp, (unsigned long)mtuNoRsp]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real centralManager:central didConnectPeripheral:peripheral];
    }
}

- (void)centralManager:(CBCentralManager *)central
    didDisconnectPeripheral:(CBPeripheral *)peripheral
                      error:(NSError *)error {
    BCLog([NSString stringWithFormat:@"DISCONNECTED | %@ | %@ | %@",
           peripheral.name ?: @"", peripheral.identifier.UUIDString, BCErr(error)]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real centralManager:central
            didDisconnectPeripheral:peripheral
                              error:error];
    }
    BCCopyLog(@"disconnect", YES);
}

- (void)centralManager:(CBCentralManager *)central
    didFailToConnectPeripheral:(CBPeripheral *)peripheral
                         error:(NSError *)error {
    BCLog([NSString stringWithFormat:@"CONNECT-FAILED | %@ | %@ | %@",
           peripheral.name ?: @"", peripheral.identifier.UUIDString, BCErr(error)]);
    if ([self.real respondsToSelector:_cmd]) {
        [self.real centralManager:central
            didFailToConnectPeripheral:peripheral
                                 error:error];
    }
}

@end

#pragma mark - CBPeripheral hooks

@implementation CBPeripheral (BLECapture)

- (void)bc_writeValue:(NSData *)data
    forCharacteristic:(CBCharacteristic *)characteristic
                 type:(CBCharacteristicWriteType)type {
    BCLog([NSString stringWithFormat:@"WRITE | %@ | %lu | %@ | %@",
           characteristic.UUID.UUIDString, (unsigned long)data.length, BCHex(data),
           type == CBCharacteristicWriteWithResponse ? @"withRsp" : @"withoutRsp"]);
    [self bc_writeValue:data forCharacteristic:characteristic type:type];
}

- (void)bc_readValueForCharacteristic:(CBCharacteristic *)characteristic {
    BCLog([NSString stringWithFormat:@"READ-REQ | %@", characteristic.UUID.UUIDString]);
    [self bc_readValueForCharacteristic:characteristic];
}

- (void)bc_setNotifyValue:(BOOL)enabled forCharacteristic:(CBCharacteristic *)characteristic {
    BCLog([NSString stringWithFormat:@"NOTIFY-SET | %@ | %@",
           characteristic.UUID.UUIDString, enabled ? @"on" : @"off"]);
    [self bc_setNotifyValue:enabled forCharacteristic:characteristic];
}

- (void)bc_discoverServices:(NSArray<CBUUID *> *)serviceUUIDs {
    BCLog([NSString stringWithFormat:@"DISCOVER-SERVICES | %@",
           serviceUUIDs ?: @"(all)"]);
    [self bc_discoverServices:serviceUUIDs];
}

- (void)bc_discoverCharacteristics:(NSArray<CBUUID *> *)characteristicUUIDs
                        forService:(CBService *)service {
    BCLog([NSString stringWithFormat:@"DISCOVER-CHARS | %@ | %@",
           service.UUID.UUIDString, characteristicUUIDs ?: @"(all)"]);
    [self bc_discoverCharacteristics:characteristicUUIDs forService:service];
}

- (void)bc_setDelegate:(id<CBPeripheralDelegate>)delegate {
    if (delegate && ![delegate isKindOfClass:[BCPeripheralProxy class]]) {
        BCPeripheralProxy *proxy = objc_getAssociatedObject(self, &kBCPeripheralProxyKey);
        if (!proxy) {
            proxy = [[BCPeripheralProxy alloc] init];
            objc_setAssociatedObject(self, &kBCPeripheralProxyKey, proxy,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        proxy.real = delegate;
        [self bc_setDelegate:proxy];
    } else {
        [self bc_setDelegate:delegate];
    }
}

@end

#pragma mark - CBCentralManager hooks

@implementation CBCentralManager (BLECapture)

- (instancetype)bc_initWithDelegate:(id<CBCentralManagerDelegate>)delegate
                              queue:(dispatch_queue_t)queue
                            options:(NSDictionary<NSString *, id> *)options {
    id<CBCentralManagerDelegate> wrapped = delegate;
    BCCentralProxy *proxy = nil;
    if (delegate && ![delegate isKindOfClass:[BCCentralProxy class]]) {
        proxy = [[BCCentralProxy alloc] init];
        proxy.real = delegate;
        wrapped = proxy;
    }
    CBCentralManager *result = [self bc_initWithDelegate:wrapped queue:queue options:options];
    if (proxy && result) {
        objc_setAssociatedObject(result, &kBCCentralProxyKey, proxy,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return result;
}

- (instancetype)bc_initWithDelegate:(id<CBCentralManagerDelegate>)delegate
                              queue:(dispatch_queue_t)queue {
    id<CBCentralManagerDelegate> wrapped = delegate;
    BCCentralProxy *proxy = nil;
    if (delegate && ![delegate isKindOfClass:[BCCentralProxy class]]) {
        proxy = [[BCCentralProxy alloc] init];
        proxy.real = delegate;
        wrapped = proxy;
    }
    CBCentralManager *result = [self bc_initWithDelegate:wrapped queue:queue];
    if (proxy && result) {
        objc_setAssociatedObject(result, &kBCCentralProxyKey, proxy,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return result;
}

- (void)bc_setDelegate:(id<CBCentralManagerDelegate>)delegate {
    if (delegate && ![delegate isKindOfClass:[BCCentralProxy class]]) {
        BCCentralProxy *proxy = objc_getAssociatedObject(self, &kBCCentralProxyKey);
        if (!proxy) {
            proxy = [[BCCentralProxy alloc] init];
            objc_setAssociatedObject(self, &kBCCentralProxyKey, proxy,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        proxy.real = delegate;
        [self bc_setDelegate:proxy];
    } else {
        [self bc_setDelegate:delegate];
    }
}

- (void)bc_connectPeripheral:(CBPeripheral *)peripheral
                     options:(NSDictionary<NSString *, id> *)options {
    BCLog([NSString stringWithFormat:@"CONNECT-REQ | %@ | %@",
           peripheral.name ?: @"", peripheral.identifier.UUIDString]);
    [self bc_connectPeripheral:peripheral options:options];
}

- (void)bc_cancelPeripheralConnection:(CBPeripheral *)peripheral {
    BCLog([NSString stringWithFormat:@"DISCONNECT-REQ | %@ | %@",
           peripheral.name ?: @"", peripheral.identifier.UUIDString]);
    [self bc_cancelPeripheralConnection:peripheral];
}

- (void)bc_scanForPeripheralsWithServices:(NSArray<CBUUID *> *)serviceUUIDs
                                  options:(NSDictionary<NSString *, id> *)options {
    BCLog([NSString stringWithFormat:@"SCAN-START | %@", serviceUUIDs ?: @"(all)"]);
    [self bc_scanForPeripheralsWithServices:serviceUUIDs options:options];
}

- (void)bc_stopScan {
    BCLog(@"SCAN-STOP");
    [self bc_stopScan];
}

@end

#pragma mark - Install

static void BCSwizzle(Class cls, SEL orig, SEL repl) {
    Method o = class_getInstanceMethod(cls, orig);
    Method r = class_getInstanceMethod(cls, repl);
    if (!o || !r) {
        NSLog(@"[BLECapture] swizzle failed: %@ %@",
              NSStringFromClass(cls), NSStringFromSelector(orig));
        return;
    }
    if (class_addMethod(cls, orig, method_getImplementation(r),
                        method_getTypeEncoding(r))) {
        class_replaceMethod(cls, repl, method_getImplementation(o),
                            method_getTypeEncoding(o));
    } else {
        method_exchangeImplementations(o, r);
    }
}

__attribute__((constructor))
static void BCInit(void) {
    gLock = [[NSLock alloc] init];
    gFmt = [[NSDateFormatter alloc] init];
    gFmt.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    gFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    NSString *docs = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    gLogPath = [docs stringByAppendingPathComponent:@"ble_capture.log"];

    BCSwizzle([CBPeripheral class],
              @selector(writeValue:forCharacteristic:type:),
              @selector(bc_writeValue:forCharacteristic:type:));
    BCSwizzle([CBPeripheral class],
              @selector(readValueForCharacteristic:),
              @selector(bc_readValueForCharacteristic:));
    BCSwizzle([CBPeripheral class],
              @selector(setNotifyValue:forCharacteristic:),
              @selector(bc_setNotifyValue:forCharacteristic:));
    BCSwizzle([CBPeripheral class],
              @selector(discoverServices:),
              @selector(bc_discoverServices:));
    BCSwizzle([CBPeripheral class],
              @selector(discoverCharacteristics:forService:),
              @selector(bc_discoverCharacteristics:forService:));
    BCSwizzle([CBPeripheral class],
              @selector(setDelegate:),
              @selector(bc_setDelegate:));

    BCSwizzle([CBCentralManager class],
              @selector(initWithDelegate:queue:options:),
              @selector(bc_initWithDelegate:queue:options:));
    BCSwizzle([CBCentralManager class],
              @selector(initWithDelegate:queue:),
              @selector(bc_initWithDelegate:queue:));
    BCSwizzle([CBCentralManager class],
              @selector(setDelegate:),
              @selector(bc_setDelegate:));
    BCSwizzle([CBCentralManager class],
              @selector(connectPeripheral:options:),
              @selector(bc_connectPeripheral:options:));
    BCSwizzle([CBCentralManager class],
              @selector(cancelPeripheralConnection:),
              @selector(bc_cancelPeripheralConnection:));
    BCSwizzle([CBCentralManager class],
              @selector(scanForPeripheralsWithServices:options:),
              @selector(bc_scanForPeripheralsWithServices:options:));
    BCSwizzle([CBCentralManager class],
              @selector(stopScan),
              @selector(bc_stopScan));

    BCLog([NSString stringWithFormat:@"=== BLECapture loaded bundle=%@ ===",
           [NSBundle mainBundle].bundleIdentifier]);

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidEnterBackgroundNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification *note) {
                    BCCopyLog(@"background", NO);
                }];
}
