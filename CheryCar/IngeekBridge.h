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

NS_ASSUME_NONNULL_END
