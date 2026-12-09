#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 运行时把 IngeekDK / Ares 载进来（dlopen）。框架按资源拷到 .app/Frameworks，
/// 不做链接依赖：缺框架时 App 照样能启动，只是这里返回失败原因。
FOUNDATION_EXPORT NSString *IGKLoadFrameworks(void);

/// 列出运行时能看到的厂商类（按前缀过滤：Ingeek / VCK / Ares）
FOUNDATION_EXPORT NSString *IGKListClasses(void);

/// 把某个类的全部实例方法/类方法的 选择器 + 类型编码 打印出来
FOUNDATION_EXPORT NSString *IGKDumpClass(NSString *className);

/// 依次 dump 这几个类，拼成一段可复制的文本
FOUNDATION_EXPORT NSString *IGKDumpAll(void);

/// 初始化 SDK 并尝试取本地钥匙材料（异步，回调在主队列）。
/// appId / mobile / usersig / userId 用我们已有的会话值；
/// companyId / url 允许传空串，SDK 会报具体缺什么。
FOUNDATION_EXPORT void IGKProvision(NSString *appId,
                                    NSString *userId,
                                    NSString *mobile,
                                    NSString *usersig,
                                    NSString *companyId,
                                    NSString *url,
                                    NSString *vin,
                                    void (^completion)(NSString *log));

/// 崩溃前哨：每一步调用前先落盘一行，闪退后重开 App 就能看到死在哪
FOUNDATION_EXPORT void IGKTraceClear(void);
FOUNDATION_EXPORT NSString *IGKTraceRead(void);

/// 第 1 级（最安全）：只用 sharedInstance + getAccessToken（参数全是对象）
FOUNDATION_EXPORT NSString *IGKStepToken(NSString *appId, NSString *mobile,
                                          NSString *usersig, NSString *companyId, NSString *url);

/// 第 2 级：isLocalKeyAvailable:vin: 与 queryLocalKey:（仍然是对象参数）
FOUNDATION_EXPORT NSString *IGKStepQuery(NSString *vin);

/// 第 3 级（可能崩）：initVirtualkey:userMobileNo:usersig:session:companyID:url:success:failure:
FOUNDATION_EXPORT void IGKStepInit(NSString *appId, NSString *userId, NSString *mobile,
                                   NSString *usersig, NSString *companyId, NSString *url,
                                   void (^completion)(NSString *log));

/// 第 0 级：只调无参/单参的轻方法（版本、状态、setAppId、updateAppToken）
FOUNDATION_EXPORT NSString *IGKStepHealth(NSString *appId, NSString *usersig);

/// 第 1 级（改）：用 IngeekSecureKeyKit 的配置字典入口初始化
FOUNDATION_EXPORT void IGKStepInitWithConfig(NSDictionary *config, void (^completion)(NSString *log));

/// 读某个对象实例的全部 ivar（名字 + 类型 + 值）。用来把 SDK 内部
/// 配置（appId / companyId / url / serverInfo）直接读出来，不用翻 ipa。
FOUNDATION_EXPORT NSString *IGKDumpIVars(NSString *className);

/// 用 DigitalKeyKit 的正门 initWithConfiguration: 初始化（单字典参数）
FOUNDATION_EXPORT NSString *IGKInitWithConfiguration(NSDictionary *config);

/// 用 IngeekConfiguration 对象初始化（按 ivar 名 KVC 填字段）
/// 字段名实测为：appId / appToken / userId / mobile / baseUrl / path / session / companyId / deviceId / extra
FOUNDATION_EXPORT NSString *IGKInitWithConfigObject(NSDictionary *fields);

/// 第二步：installTA（无参，装 TA 模块）
FOUNDATION_EXPORT NSString *IGKStepInstallTA(void);

/// 第三步：initSecondStep:（单对象参数，真正的第二阶段初始化）
FOUNDATION_EXPORT NSString *IGKStepSecondStep(void);

/// 第四步：getAccessToken（此时已有 currentUser 上下文）
FOUNDATION_EXPORT NSString *IGKStepAccessToken(NSString *appId, NSString *mobile,
                                               NSString *usersig, NSString *companyId, NSString *url);

/// initSecondStep: 的三种参数变体（逐个试，崩了就换下一个）
FOUNDATION_EXPORT NSString *IGKSecondStepWith(NSString *mode, NSString *deviceId);

/// SecureKeyKit 配置初始化（1 字典 + 2 block，最小签名）
FOUNDATION_EXPORT void IGKSecureInit(NSDictionary *config, void (^completion)(NSString *log));

/// SecureKeyKit 正门（6 对象 + 2 block）
FOUNDATION_EXPORT void IGKSecureInitVirtualkey(NSString *appId, NSString *mobile, NSString *usersig,
                                               NSString *session, NSString *companyId, NSString *url,
                                               void (^completion)(NSString *log));

/// 给 currentUser / configuration 补写大写键（AppId/AppToken/...）
/// 依据：getAccessToken 内部 setObject:forKey:"AppId" 时值为 nil 而崩。
FOUNDATION_EXPORT NSString *IGKPatchCaps(NSDictionary *fields);

NS_ASSUME_NONNULL_END
