#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 列出运行时能看到的厂商类（按前缀过滤：Ingeek / VCK / Ares）
FOUNDATION_EXPORT NSString *IGKListClasses(void);

/// 把某个类的全部实例方法/类方法的 选择器 + 类型编码 打印出来
FOUNDATION_EXPORT NSString *IGKDumpClass(NSString *className);

/// 依次 dump 这几个类，拼成一段可复制的文本
FOUNDATION_EXPORT NSString *IGKDumpAll(void);

NS_ASSUME_NONNULL_END
