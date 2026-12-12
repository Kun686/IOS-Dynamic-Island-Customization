# 0.7.85（107）更新功能复核

基线为 `8399e1c4d378a801f67919a53e22dbf11d998eca`。当前根目录的 `Resources/Info.plist:23–24,38–39` 标为 2.0 / c016dd82。该工程没有更新服务，请保留它原有的代码和资源。

## 生成可构建的 0.7.85 工程

在当前工作区根目录运行，将 `BASE` 设为上述基线的绝对路径。脚本只读取输入，输出为 `.build/` 中新建的独立工程路径。首次构建需安装 Xcode、项目所用的 Theos 头文件及 ldid。

```sh
set -eu
PROJECT=$(python3 devkit/0.7.85/prepare.py "$BASE")
(cd "$PROJECT" && IK_PNG_ICONS=1 IK_SUFFIX=review sh "$BASE/build.sh")
```

如果 107 工程还有其他编辑，用 `python3 devkit/0.7.85/prepare.py "$BASE" --source "$SOURCE"` 生成合并结果。`prepare.py:14–42` 校验原版三个文件的 SHA-256，在内存中生成差异。`prepare.py:45–79` 仅在新目录中应用差异，禁用模糊匹配。冲突时删除本次临时工程并报告文件名。输入工程及当前任务分支均不会被切换或覆盖。

| 目标位置 | 变更依据 |
| --- | --- |
| `sources/IKStore.swift:68–95,160–168,227–259,287–319` | `IKUpdates.swift:68–95,160–168,227–259,287–319` 仅使用本站摘要头像，恢复随包头像，打开固定下载页 |
| `sources/IKViews.swift:1845–1847` | `prepare.py:32–35` 修改共享下载按钮的两处调用 |
| `Resources/Info.plist:40–44` | `prepare.py:36–37` 删除空的直连域名列表，保留原更新接口 |

本目录的 `Resources/` 只供独立测试。安装包取用输入工程自己的资源。生成的工程不包含更新站。唯一维护的站点在根目录 `update-site/`，与已有 0.7.85 分支集成时需按原版核对站点差异，保留现有数据目录及部署配置。升级和回滚步骤见 `update-site/README.md:5–10`。

## 直接从当前工作区复测

在项目根目录执行。需要 Python 3.9+、SQLite 3.35+，以及启用 cURL、GD、ZIP、DOM、iconv 和 PDO SQLite 的 PHP 8.1+。四种图片样本用 GD 编码，测试服务禁用 GD 解码。所有发布操作都在临时数据库和回环服务器上执行。

```sh
mkdir -p .build/update-check/tmp
export TMPDIR="$PWD/.build/update-check/tmp/"
python3 devkit/test-legacy.py
python3 devkit/test-upgrade.py
python3 devkit/test-no-gd.py
```

在安装了 Xcode 和 Mac Catalyst 的 Mac 上可另外运行以下命令。独立客户端直接编译 `IKUpdates.swift:1–338`，运行 Swift 断言并连接临时 PHP 站点。WebKit 直接读取站点源码。

```sh
sh devkit/0.7.85/test-client.sh
xcrun clang -fobjc-arc -Wno-deprecated-declarations -framework Cocoa -framework WebKit devkit/test-update-layout.m -o .build/update-check/layout
python3 devkit/test-update-site.py --layout --source .build/update-check/layout .build/update-check/home.png
```

若有完整 0.7.85 工程和两个历史 TIPA，分别将 `BASE`、`PACKAGES` 指向工程和安装包目录。以下命令使用该工程的头文件编译完整 IKStore、测试 HUD 启动限制，并由原版 PHP 创建 v4 数据库。安装包目录应含 0.7.84 和 0.7.85 两个原版文件。

```sh
python3 devkit/0.7.85/test-prepare.py "$BASE"
sh devkit/0.7.85/test-client.sh "$BASE"
python3 devkit/test-upgrade.py --old-site "$BASE/update-site" --packages "$PACKAGES"
```

若要实测抓图，给测试进程设置 `IK_TEST_AVATAR_URL` 后运行 `python3 devkit/test-no-gd.py --live`。该模式通过真实 DNS 和 PHP cURL 请求图片，要求目标域名解析到公网 IPv4。测试只修改临时站点，正式站的网络和防盗链仍需在部署主机验证。
