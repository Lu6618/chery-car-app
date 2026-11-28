// 构建时由 GitHub Actions 用仓库 Secret 替换占位符。
// 真值绝不提交进仓库；本地未注入时为占位字符串，签名会失败但不影响编译与界面预览。
// CHERY_THIRD_KEY —— A 线 cloudrive 信封签名
let THIRD_KEY = "INJECTED_AT_BUILD"
// CHERY_ASC_KEY —— B 线 lioncloud 全局密钥（HMAC-SHA256，见 AscAPI）
let ASC_KEY = "INJECTED_ASC_AT_BUILD"
// 注：高德 Key 不内置（Lu 2026-11-28 定）：只在设置页手填、存本机（app.amapKey）。
