# 离线设置控件

在本目录执行 `npm ci --ignore-scripts` 和 `npm run build` 更新 `Resources/GlassSettings/`。Xcode 直接打包该目录，iPhone 无需访问网站或安装 Node。依赖版本和完整性校验在 `package-lock.json`；随包的许可证在 `ThirdPartyNotices.txt`。

`src/components/liquid-glass/` 保存本地官方副本中五个控件及其相对导入的原文件。应用逻辑在 `src/settings.tsx`，正常设置入口使用 `sources/IKGlassControls.swift` 注册当前可见控件。用户的改变通过当前行的绑定提交给现有 Store。侧边返回、系统取色器、相册、文件和岛的实况预览由原生页面负责。

在本目录执行 `npm ci --ignore-scripts`、`npm run build` 和 `npm test` 可复跑打包后的 DOM 交互测试。锁文件包含 jsdom 27.4.0，仅在开发环境使用。执行仓库根目录的 `sh devkit/test-glass-fallback.sh` 可验证当前原生控件、滑杆编辑结束和逐行绘制接管。导航玻璃折射同一网页中按钮下的渐变。WebKit 无法取样其下方的 UIKit 内容。
