// 构建时由 GitHub Actions 用仓库 Secret CHERY_THIRD_KEY 替换占位符。
// 真值绝不提交进仓库；本地未注入时为占位字符串，签名会失败但不影响编译与界面预览。
let THIRD_KEY = "INJECTED_AT_BUILD"
