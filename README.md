# TouchBarLyrics

在 MacBook Pro 的 **Touch Bar** 上显示当前歌曲的逐行歌词，附带 ⏮ ⏯ ⏭ 播放控制。通过系统 MediaRemote 获取网易云音乐、Apple Music 等播放器的播放信息。

运行环境：macOS 13+、带 Touch Bar 的 MacBook Pro。原版本已在 macOS Sonoma 14.6 / MacBookPro16,2 验证；其他系统与机型需实机确认。Touch Bar 与 MediaRemote 使用私有接口，系统升级可能影响可用性。

## 构建与启动

```bash
./build.sh
open TouchBarLyrics.app
```

默认产物位于项目目录。也可以显式指定安装位置：

```bash
./build.sh "$HOME/TouchBarLyrics.app"
```

编译、组装、ad-hoc 签名和签名校验成功后才替换目标 app。构建不会启动程序，也不会修改 LaunchAgent。更新正在运行的程序后，需要退出旧进程再打开新 app。

## 歌词匹配

- 先只读访问当前用户的网易云本地历史库，同时读取 WAL 中尚未合并的新记录。历史记录也必须通过歌名、歌手、时长校验。
- 没有可靠历史记录时，立即搜索网易云；缺词或查询失败时继续尝试其他匹配候选与 QQ 音乐。
- 歌名保留 Live、Remix、Cover、伴奏等版本文字；系统可能只提供合作歌曲的一位歌手：允许系统歌手名单是候选完整名单的子集，此时必须同时具备时长，且相差不超过 2 秒；歌手名单完全一致时，时长容差为时长的 1.5%，限制在 2–5 秒。
- 没有歌手信息时，至少需要歌名和时长；相近评分的多个候选会被拒绝。
- 这是一项保守的匹配策略。平台命名不同、歌手不匹配、时长不符或缺少同步歌词时，可能显示“暂无可靠歌词”。仅靠这些元数据仍无法区分全部录音，不能保证每首歌曲都匹配成功。
- 单次请求总等待时间最多约 25 秒；只有一次延迟历史查询重试，不再先等三分多钟。网络失败不写入缓存；成功缓存最多 128 首，区分歌名、歌手和时长。
- 切歌会取消旧网络请求，并使用请求代次隔离结果，包括快速 A → B → A。同名换歌手、明显改变时长以及补齐时长也会重新查词。

## 同步与 Touch Bar

- 初次接入按 MediaRemote 的 elapsed、timestamp、rate 计算进度，随后用单调时钟推进。
- 暂停冻结进度，暂停时拖动直接落到新位置；恢复时保留新的进度快照，旧快照不会累加整段暂停时间。
- 歌词条宽度 360pt，超长歌词水平滚动。♪ 按钮可以重新展开；切歌、恢复播放及解锁/唤醒时也会重新展开。
- 收起使用系统左侧 ✕。取消了每 90 秒强制展开的定时器。
- 私有接口缺失时在启动阶段报错；监听、定时器和正在进行的查词请求在停止时清理。

## 测试

```bash
./tests/run.sh
```

使用 macOS Command Line Tools 直接编译，HTTP 通过 `NSURLProtocol` 离线模拟，不访问实际音乐接口。测试包括匹配与版本拒绝、LRC 多时间戳、暂停/拖动/恢复、切歌竞态、缓存隔离、HTTP/JSON/网络异常、SQLite WAL 与延迟写入、取消以及真实 25 秒总超时，整体约半分钟。

这些测试不能替代真实播放器、外部接口与 Touch Bar 的实机验收。

## 诊断日志

正常运行会写入 `~/Library/Logs/TouchBarLyrics.log`，记录当前歌曲、历史 ID 命中、候选拒绝原因、HTTP/解析错误和最终结果，不记录歌词正文。日志超过约 512KB 时轮换为 `TouchBarLyrics.previous.log`，最多保留两份。

## 开机自启

项目不会自动安装 LaunchAgent。已有配置可按原方式管理：

```bash
launchctl list | grep -i touchbarlyrics
```

加载或卸载时请使用实际的 plist 文件路径及 label；label 不一定等于 app 的 Bundle Identifier。LaunchAgent 的 `ProgramArguments` 使用 app 可执行文件的绝对路径，改变安装位置后需同步修改已有配置。

## 目录

```text
src/
  main.m                   入口与启动自检
  TBPrivate.h/.m           Touch Bar 私有接口加载与能力检查
  TBMediaRemote.h/.m       串行播放信息请求、通知、轮询与生命周期
  TBPlaybackState.h/.m     歌曲身份和播放时钟
  TBTrackMatcher.h/.m      保守的歌曲匹配规则
  TBDiagnostics.h/.m       有大小上限的本地诊断日志
  TBLRCParser.h/.m         不可变歌词行与 LRC 解析
  TBLyrics.h/.m            可取消、有限时的查词流程与缓存
  TBTouchBarController.h/.m Touch Bar UI 与请求代次管理
build.sh                   构建与 ad-hoc 签名
tests/                     离线回归测试
```

个人学习用途。
