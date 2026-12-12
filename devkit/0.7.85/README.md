# 0.7.85（107）更新功能复核

基线为 `8399e1c4d378a801f67919a53e22dbf11d998eca`。根目录的 `Resources/Info.plist:23–24,38–39` 标为 2.0 / c016dd82，根工程没有更新服务。此目录保留 0.7.85 的完整文件供核对，根工程不会编译这里的 Swift 文件。

## 0.7.85 工程中的对应位置

| 此目录内的文件 | 在 0.7.85 工程中的位置 | 改动 |
| --- | --- | --- |
| `sources/IKStore.swift:68–95,160–168,227–259,287–319` | `sources/IKStore.swift` | 只用本站摘要头像，恢复随包头像，打开固定下载页 |
| `sources/IKViews.swift:1845–1847` | `sources/IKViews.swift` | 下载按钮使用下载页 |
| `Resources/Info.plist:40–44` | `Resources/Info.plist` | 保留更新接口，移除空的直连域名列表 |
| `Resources/Settings.bundle/AboutAvatar.png` | 同路径 | 仅供测试，内容与 107 包内文件一致 |

更新站在根目录的 `update-site/`，站点源码与测试保持 0.7.85 的相对路径。对照基线时，服务端变更集中在 `releases.php:43–98,122–131,164–195,244–311`、`uploads.php:123–213`、`public/admin.php:28–46,83–140,150–175`、`public/admin.js:106–119`、`public/api.php:11–22`、`public/avatar.php:8–17` 和 `public/download.php:10–23`。部署和回滚见 `update-site/README.md:5–10`。其余 PHP、首页、样式、图标、二维码与数据目录访问限制沿用原版。

## 直接从当前工作区复测

在项目根目录执行。需要 Python 3.9+、SQLite 3.35+，以及启用 cURL、GD、ZIP、DOM、iconv 和 PDO SQLite 的 PHP 8.1+。四种图片样本用 GD 编码，测试服务禁用 GD 解码。所有发布操作都在临时数据库和回环服务器上执行。

```sh
mkdir -p .build/update-check/tmp
export TMPDIR="$PWD/.build/update-check/tmp/"
python3 devkit/test-legacy.py
python3 devkit/test-upgrade.py
python3 devkit/test-no-gd.py
```

在安装了 Xcode 和 Mac Catalyst 的 Mac 上可另外运行以下命令。独立客户端测试从本目录 `sources/IKStore.swift:1–338` 提取发布服务编译，运行 Swift 断言并连接临时 PHP 站点。WebKit 直接读取站点源码。

```sh
sh devkit/0.7.85/test-client.sh
xcrun clang -fobjc-arc -Wno-deprecated-declarations -framework Cocoa -framework WebKit devkit/test-update-layout.m -o .build/update-check/layout
python3 devkit/test-update-site.py --layout --source .build/update-check/layout .build/update-check/home.png
```

若有完整 0.7.85 工程和两个历史 TIPA，分别将 `BASE`、`PACKAGES` 指向工程和安装包目录。以下命令使用该工程的头文件编译完整 IKStore、测试 HUD 启动限制，并由原版 PHP 创建 v4 数据库。安装包目录应含 0.7.84 和 0.7.85 两个原版文件。

```sh
sh devkit/0.7.85/test-client.sh "$BASE"
python3 devkit/test-upgrade.py --old-site "$BASE/update-site" --packages "$PACKAGES"
```

若要实测抓图，给测试进程设置 `IK_TEST_AVATAR_URL` 后运行 `python3 devkit/test-no-gd.py --live`。该模式通过真实 DNS 和 PHP cURL 请求图片，要求目标域名解析到公网 IPv4。测试只修改临时站点，正式站的网络和防盗链仍需在部署主机验证。
