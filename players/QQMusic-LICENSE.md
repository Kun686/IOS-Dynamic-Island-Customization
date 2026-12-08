# QQ Music local interface
The bundled QLSClient, QLSProtocol and QMLPublishedLine implementations come from the user-provided QQ音乐调用逻辑 source archive, plugin 0.6.7 and receiver 1.5.0. QLSProtocol's include path is adjusted for this project. The companion deb is the archive's original 0.6.7 binary.

# Reused implementation

`Sources/QMLCore.m` 中的 `QMLWholeLyricSelector` 及 `Sources/QMLHooks.m` 的整段歌词入口筛选思路改编自本机已有 IslandKit 工程：

`/Users/yichen/Desktop/协作/workspaces/duo/7609e8fb/7e6fd2c8/write/players/IKHostModel.m`

0.2.0 的 `Sources/QMLLink.m` 中 QRC/LRC 时间标签解析还参考并改编自同工程的 `sources/IKLyricsTimeline.m`，增加对象关联、内容分类与有界缓存。没有带入 IslandKit 的悬浮窗或在线歌词服务。

0.6.0 的 `Sources/QMLExternalServer.m` 参考现有 `sources/IKLyricsTimeline.m` 的非阻塞 socket、poll 截止时间和描述符释放方式，实现独立的 loopback HTTP 只读接口；没有引入其私有 Unix socket 协议或宿主 SDK。网络、文件、随机数和 Python 接收程序仅使用系统 API / 标准库。保留原工程许可如下。

MIT License

Copyright (c) 2023 Lessica

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
