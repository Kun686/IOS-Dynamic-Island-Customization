# 离线设置控件

在本目录执行 `npm ci --ignore-scripts` 和 `npm run build` 更新 `Resources/GlassSettings/`。Xcode 直接打包该目录，iPhone 无需访问网站或安装 Node。依赖版本和完整性校验在 `package-lock.json`；随包的许可证在 `ThirdPartyNotices.txt`。

`src/components/liquid-glass/` 保存本地官方副本中五个控件及其相对导入的原文件。应用逻辑在 `src/settings.tsx`，正常设置入口使用 `sources/IKGlassControls.swift` 注册当前可见控件。用户的改变通过当前行的绑定提交给现有 Store。侧边返回、系统取色器、相册、文件和岛的实况预览由原生页面负责。

从仓库根目录执行 `NODE_PATH=/path/to/node_modules node devkit/test-glass-controls.cjs` 可以复跑 DOM 交互测试，测试环境需要 jsdom 27。该测试直接执行打包后的 JS，检查消息与状态；视觉和 WebGL 帧另在设备上验收。
