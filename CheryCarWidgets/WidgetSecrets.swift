// 构建时由 GitHub Actions 用仓库 Secret 替换占位符：与主 App
// CheryCar/Secrets.swift 同一 Secret（CHERY_THIRD_KEY）、同一占位串，
// ios.yml 的 Inject keys 步骤同时处理两个文件。
// 扩展进程给 cloudrive 信封签名要用；真值绝不提交进仓库，本地未注入时
// 为占位字符串，签名会失败但不影响编译与界面预览。
let WIDGET_THIRD_KEY = "INJECTED_AT_BUILD"
