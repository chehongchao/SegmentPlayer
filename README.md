# 片段播放器 · SegmentPlayer 1.0.0

一个以「精选片段设置」为核心的开源 iPhone / iPad 本地视频播放器。SwiftUI + AVFoundation，无第三方依赖，无账号、无广告、无联网代码，不需要 iCloud 权限。MIT 许可。

## 已实现的功能

- 本地文件选择：原生 AVPlayer，优先支持 MP4 / MOV / M4V（实际还取决于视频和音频编码）。使用系统「文件」选择器；不复制、剪辑或转码原视频。
- A–B 临时循环：播放或拖动到想要的时间，分别标记 A、B，临时无限循环。
- 精选片段：同一视频保存多个有名称的起止区间，可精确输入到毫秒、编辑、删除、排序。每段单独设置 0.25–2 倍速和 0–999 次重复。单片段 0 次=无限循环；顺序或随机列表中 0 次按 1 次处理，整个列表持续循环。
- 外挂字幕：SRT / WebVTT / ASS / SSA；最多两条字幕同时显示，可独立开关、提前或延后（每次 0.25 秒），可调字号。ASS/SSA 仅解析纯文本，不渲染字体、位置、特效和卡拉 OK 动画。
- 字幕解析支持 UTF-8、UTF-16，并尝试识别 GB18030 / Big5。识别异常请将字幕转换为 UTF-8。
- 视频资料库：自动保存视频文件引用、进度、片段、字幕文字与偏移；文件访问权限失效时，重新选择原视频即可尝试恢复设置。以文件名和文件大小关联记录，重命名或更换不同文件可能无法自动匹配；不要用同名同大小的不同视频。
- JSON 备份：导出和导入当前视频的片段设置，包含片段 ID、名称、A/B 时间、倍速及次数，不含视频或字幕。导入时校验视频文件名和时长，按片段 ID 合并，不会覆盖其它 ID 的记录。
- 播放控制：播放/暂停，进度条，前后跳 5 秒，变速，横竖屏与最大化视频视图。

## 仅用 GitHub 网页构建（无需 Mac）

1. 解压下载的源码 ZIP。打开 [GitHub 新建仓库](https://github.com/new)，例如命名 `SegmentPlayer`。公开仓库的标准 GitHub-hosted runner 通常免费；私有仓库可能消耗构建额度。先不要把个人视频或字幕上传到仓库。
2. 将 ZIP 内的**全部内容**上传到仓库根目录（不是在仓库里再套一层 SegmentPlayer 文件夹）。需要看到 `SegmentPlayer/`、`SegmentPlayer.xcodeproj/`、`Tests/`、`README.md`、`.github/workflows/build-ipa.yml`。网页点击 **Add file → Upload files**，然后 Commit changes。文件夹上传推荐使用电脑浏览器。
3. `.github` 是隐藏文件夹。如果网页上传漏掉它，请单独在仓库点击 **Add file → Create new file**，文件名填写 `.github/workflows/build-ipa.yml`，把压缩包中的同名文件的完整内容粘贴进去，再提交。GitHub 会自动创建对应目录。其他文件也需要保留原目录结构。
4. 打开仓库的 **Actions** 页，首次使用时按页面提示启用工作流。选择左侧 **Build unsigned IPA**，点击 **Run workflow → Run workflow**。首次提交到 main/master 也会自动触发构建。
5. 等该次构建显示绿色勾号，进入该次 run 页面，底部 **Artifacts** 下载 `SegmentPlayer-unsigned-IPA`。下载的是 ZIP，解压后得到 `SegmentPlayer-unsigned.ipa` 和 SHA-256 校验文件。
6. 用你已有的合法 iOS 自签/侧载工具（如 Sideloadly、AltStore 或兼容系统的 TrollStore）安装 IPA。此工作流只生成**未签名 IPA**，不需要上传 Apple ID、证书、描述文件或任何 Secret，也不负责绕过系统签名限制。不同签名工具、账号和 iOS 版本的安装能力不同。

### Windows / Linux 已装 Git 时的替代上传方法

在解压目录（包含 `.github` 的那一层）打开终端：

```sh
git init
git add .
git commit -m "Initial SegmentPlayer project"
git branch -M main
git remote add origin https://github.com/你的用户名/你的仓库名.git
git push -u origin main
```

将用户名、仓库名替换为实际值。如果 Git 提示登录或设置用户名和邮箱，按提示操作。仓库最好先建成空仓库。

## 如何使用

1. 点击顶部文件夹图标，从 iOS「文件」选一个可播放的 MP4/MOV/M4V。等待视频加载完成。
2. 在「外挂字幕」区域点添加，选择 SRT、VTT 或 ASS/SSA。可再添加第二条字幕并分别调整延时。
3. 拖动进度条或播放到开始处，点 A；到结束处点 B。点「临时循环」即可预览。若要长期保存，点「保存 / 编辑」，修改名称、起止时间、循环次数和倍速后保存。
4. 在「精选片段」区点击某一行的播放按钮，或点「顺序循环」「随机循环」。用行尾菜单编辑、排序、移除。退出循环后继续普通播放。
5. 点击顶部资料库，可重新打开原视频并恢复记录。如果系统文件提供者的授权失效，会要求重新选择原文件。卸载 App 可能丢失资料库，建议定期导出片段 JSON。
6. 「导出设置」将 JSON 保存至文件；重新安装后先选择同名原视频，再点「导入设置」。JSON 不含视频本身、字幕文件或字幕偏移，因此字幕需要另外保存。

## 当前版本的边界

- 最低 iOS/iPadOS 16；支持 iPhone 和 iPad；未启用云同步或第三方播放框架。
- AVPlayer 不能保证 MKV、AVI、RMVB、DTS/TrueHD 等格式和编码的播放；没有 SMB/WebDAV/FTP 浏览器。系统文件提供者可访问的文件能否打开取决于其权限和本地可用性。
- 播放边界使用 AVPlayer 边界观察、40ms 周期观察和零容差 seek；实际延迟与视频关键帧、系统解码及 I/O 有关，不能保证无缝循环或逐帧精确。最短片段 0.2 秒。
- 资料库只保存元数据和解析后的字幕文字，不会把视频复制到应用目录。如果系统需要从 iCloud 或其他提供者下载原文件，下载行为由文件提供者决定。
- 本地 Linux 环境通过 17 项核心测试、Swift 语法解析、Xcode 工程和 Info.plist 格式检查，但无法在此使用 Xcode / iOS SDK 进行完整类型检查、IPA 真机测试或签名。第一次 Actions 构建才会验证整个 Xcode 工程；若失败，请打开红色步骤，下载 `Xcode-build-log`（若存在），检查第一条 `error:`。运行成功也需要在真机验证循环、字幕、文件授权等行为。

## 文件说明

```
SegmentPlayer/
  SegmentPlayerApp.swift    应用入口与音频会话
  ContentView.swift         中文界面、文件选择、片段编辑、字幕管理
  PlayerModel.swift         AVPlayer、循环逻辑、文件引用、资料库
  Models.swift              片段、字幕、备份数据结构及时间格式
  Subtitles.swift           外挂字幕解析
  Assets.xcassets/          应用图标
  Info.plist                应用信息
SegmentPlayer.xcodeproj/    Xcode 工程与共享 scheme
Tests/main.swift            可独立运行的核心逻辑测试
.github/workflows/build-ipa.yml  自动构建、封装、上传 IPA
```

如果遇到构建错误，优先检查文件目录是否完整、工作流是否正确提交，并查看 GitHub Actions 详细日志。不要将你的签名证书、Apple ID 密码或个人视频上传到公开仓库。
