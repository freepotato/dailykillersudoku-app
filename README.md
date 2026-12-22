# Daily Killer Sudoku for iOS

用 SwiftUI 制作的 iPhone 和 iPad 数独应用，题目来自 [dailykillersudoku.com](https://www.dailykillersudoku.com)。最低支持 iOS 17。

## 使用

打开 `DailyKiller.xcodeproj`，在 Xcode 中选择 DailyKiller scheme 和 iOS 模拟器或真机运行。真机运行需要在 Signing & Capabilities 中选择自己的开发团队。项目的默认 Bundle Identifier 为 `com.freepotato.dailykillersudoku`，如有签名冲突可自行修改。

启动时，如果最后一次修改的题目尚未完成，应用会恢复该题及其进度。其余情况进入首页。首页可以输入网站题号立即打开，也可以按题号或日期搜索已下载的题目。设置中可以改变齿轮按钮的位置。

界面语言支持简体中文和英文，默认跟随系统语言，也可以在设置中固定其中一种。主题提供浅色、深色和跟随系统三种模式。

棋盘支持点选、拖动多选、数字输入、撤销、检查、提示和重新开始。输入后自动保存。普通 Killer 和 Greater-Than Killer 均有笼边界，后者还显示笼间比较关系。

输入逻辑：在一个格子中第一次输入的数字视为最终答案；保持焦点继续输入的数字作为草稿，连同第一个数字一起以铅笔小字显示。焦点离开该格后状态重置，再次选中该格输入的数字会整体替换原有内容。

## 下载与存储

应用启动时不会自动下载题目，只在打开一道尚未保存的题号时下载该题。设置中的“下载题库”按钮由用户决定是否补齐历史题目，下载期间同一个按钮变为“停止下载”。

下载时先读取网站的最新题目，再从最小未存题号开始补齐到最新题号。每次只发一个题目请求，间隔至少 0.8 秒。已保存的题目会跳过，HTTP 404 作为缺号处理。网络或格式错误会暂停下载，下次点击按钮时从本地游标继续。已追上最新题号后下载结束，不会定时轮询。

iOS 可能在应用进入后台后暂停执行。全量下载需要应用在前台持续运行，实际耗时受网络、网站响应和系统调度影响。以 32,000 题计算，仅请求间隔约需 7.1 小时，另加请求和重试时间。首次使用无需等待全量下载。下载将已发布题目视为不变，暂不定期重新下载历史题目。

SQLite 保存题号、日期、难度以及网站棋盘和答案的原始二进制数据。进度单独保存，每格使用一个数字字节和两个笔记位掩码字节。查询按页读取元数据，打开题目时才加载棋盘。数据库位于应用的 Application Support 目录，卸载应用会删除本地数据。

网站内容及题目版权归 dailykillersudoku.com。大规模下载、分发或上架前，请确认网站条款及所需授权。应用不会提交成绩或登录网站账号。

## 开发与测试

项目没有第三方包依赖。解码器支持网站的普通数独、Killer 和 Greater-Than 编码，并检查数据长度及关系字段。网站格式变化时，同步会报错并停在对应题号，便于修复后继续。

在 macOS 上可运行解码测试

```sh
swiftc DailyKiller/Model.swift Tests/ModelTests.swift -o /tmp/model-tests
/tmp/model-tests Tests/fixtures.json
xcodebuild -project DailyKiller.xcodeproj -scheme DailyKiller -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
```

测试使用少量网站样本，验证棋盘结构、笼求和与比较关系。GitHub Actions 也会执行解码测试和模拟器编译。实际触控体验与真机签名仍需在 Apple 设备或模拟器上验证。
