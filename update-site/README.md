# 灵动岛美化更新站

这个站点提供安装包下载页、App 检查接口和管理员发布页。发布时填写安装包的 HTTPS 下载链接，版本信息保存在 SQLite。无需安装 Composer 或前端依赖。

## 部署

1. 准备 HTTPS 域名和 PHP 8.1 或以上版本，启用 PDO SQLite 和 session。解压源码，将网站根目录指向 `update-site/public/`。
2. 在运行 PHP 的进程中设置 `IK_UPDATE_ADMIN_PASSWORD`。可以用 `openssl rand -hex 24` 生成密码。给 `IK_UPDATE_DB` 设置一个位于网站根目录以外的持久文件路径，例如 `/var/lib/islandkit/releases.sqlite3`，让 PHP 工作用户拥有该目录的读写权限。首次请求会创建数据库。未指定路径时使用 `update-site/data/releases.sqlite3`。
3. 使用 PHP-FPM 时可在本网站的池配置中设置下列环境变量，应用配置后重新载入该池。Web 服务器需将请求的 `Authorization` 头传给 PHP。Nginx 的 FastCGI 配置中可使用 `fastcgi_param HTTP_AUTHORIZATION $http_authorization;`。

   ```ini
   env[IK_UPDATE_ADMIN_PASSWORD] = 替换为生成的密码
   env[IK_UPDATE_DB] = /var/lib/islandkit/releases.sqlite3
   ```

4. 打开 `https://你的域名/admin.php`，用户名是 `admin`，使用上一步的密码。把安装包放到可下载的位置，例如通过主机文件管理器放入 `public/downloads/`，或上传到对象存储。填写包内的版本号、构建号、下载链接、更新说明，选择「可选更新」或「必须更新」，然后发布。

| 地址 | 用途 |
| --- | --- |
| `/` | 查看当前版本、更新说明和下载入口 |
| `/api.php` | 供 App 匿名读取当前发布信息 |
| `/admin.php` | 登录后发布版本、调整更新方式或修正下载链接 |

接口和管理页须直连 PHP 或由反向代理转发。请让 CDN 遵循接口返回的 `Cache-Control: no-store`，以便强制策略变更在下一次检查时生效。替换网站源码时保留数据库。

## 连接测试包

打开 0.7.79（101）部署测试包的「关于」，填入完整的 `https://你的域名/api.php`，点「连接并检查更新」。首次收到本应用的有效响应后即保存地址，之后每次冷启动自动检查。域名、证书或地址填写有误时可以修改并重试。接口地址仅在未绑定的测试包中可填写。

首次部署可以先发布 **0.7.79 / 101**，此时同构建的客户端显示「已是最新版本」。发布构建 **102** 前，请先准备实际构建号为 102 的安装包。客户端按包内的 `CFBundleVersion` 比较，网站上填写的版本名用于显示。

1. 将 102 发布为「可选更新」。101 启动后可下载或「跳过此版本」。跳过后再次启动仍检查，关于页手动检查可再次查看该版本。
2. 在管理页把同一构建 102 改为「必须更新」并发布。101 下次检查时只能下载和重试。打开下载链接后仍需安装新包。管理员也可以在相同构建上撤回强制要求。
3. 安装 102 后再次启动，检查通过即可使用。网站后续发布 103 时，102 的跳过记录对它无效。

## 固定正式地址

正式分发前在 App 源码根目录设置站点并重新打包。将示例域名替换为实际部署的域名。

```sh
plutil -replace IKUpdateManifestURL -string 'https://updates.example.com/api.php' Resources/Info.plist
IK_PNG_ICONS=1 sh build.sh
```

固定地址优先于测试包保存的地址，用户在正式包中无法改站。自动检查从 0.7.79 开始生效。0.7.78 及更早版本没有此客户端，需要先安装带更新检测的版本。

已配置的客户端每次冷启动都需要收到有效响应。站点暂时不可用时显示重试，已收到的强制更新可继续显示下载入口。通过快捷指令单独启动悬浮窗也会检查。App 将下载链接交给系统打开，用户自行安装安装包。

## 接口

首次部署时返回 `{"schema":1,"appId":"com.YiChen.LDDMH","release":null}`。发布后返回以下结构。

```json
{
  "schema": 1,
  "appId": "com.YiChen.LDDMH",
  "release": {
    "version": "0.7.80",
    "build": 102,
    "required": true,
    "downloadURL": "https://downloads.example.com/island-102.tipa",
    "notes": "本版更新说明"
  }
}
```

同一构建号可以调整更新方式、说明和下载链接。新版本须提高构建号。两人同时编辑时，过期的提交会得到 HTTP 409，并重新载入线上值。数据库暂时不可用时接口返回 HTTP 503。
