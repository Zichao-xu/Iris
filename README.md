<p align="center">
  <img src="docs/Iris-Black.png" width="210" alt="Iris icon">
</p>

<h1 align="center">Iris</h1>

<p align="center">
  <strong>A native Apple Silicon Blu-ray player that keeps the disc menu.</strong>
</p>

<p align="center">
  Original HDMV navigation, external bilingual subtitles, hardware decoding<br>
  and a Liquid Glass interface — built for modern macOS.
</p>

<p align="center">
  <a href="https://github.com/Zichao-xu/Iris/releases/latest">下载</a> ·
  <a href="#功能">功能</a> ·
  <a href="#快捷键">快捷键</a> ·
  <a href="#构建">构建</a> ·
  <a href="#法律与版权">法律与版权</a>
</p>

<p align="center">
  <a href="https://github.com/Zichao-xu/Iris/releases"><img alt="GitHub release" src="https://img.shields.io/github/v/release/Zichao-xu/Iris?display_name=tag&style=flat-square"></a>
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-native-111111?style=flat-square&logo=apple">
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-3da639?style=flat-square"></a>
</p>

---

<p align="center"><img src="docs/showcase.png" width="100%" alt="Iris playing a Blu-ray disc"></p>

<p align="center"><sub>Original Blu-ray menu playback with bilingual external subtitles.</sub></p>

<p align="center"><img src="docs/iphone-preview.png" width="100%" alt="Iris iPhone 版预览，原创蓝光菜单左右两侧用虚化画面填充"></p>

<p align="center"><sub>iPhone 版开发预览 · 基于模拟器截图制作的机身效果图，使用原创演示碟。当前发布版适用于 macOS。</sub></p>

## 功能

- 读取已挂载的 Blu-ray，识别 First Play、Top Menu、HDMV 与 BD-J 能力
- 使用原始 HDMV 菜单，而不是把光盘降级成普通视频文件
- 通过 LibVLC 与 VideoToolbox 在 Apple Silicon 上进行硬件辅助播放
- 使用 libass 渲染 ASS/SSA 的原始样式、定位、矢量绘图、动画与卡拉 OK；SRT 也通过同一字幕层显示
- 字幕和配套字体保存在本地字幕库中；用户确认并保存后，按光盘版本与实际播放标题恢复校准
- 即时调整字幕时间差，支持“保存校准”和“另存并使用”；保存副本保留原始特效、附件和编码
- 字幕后台准备，静态台词复用位图，动态特效按播放帧率刷新（最高 60 帧/秒）；不复制视频画面
- 可将两集字幕按光盘主片章节边界自动衔接
- 窗口只显示画面；单行 Liquid Glass 控制栏随鼠标出现、静止 2 秒或移出窗口即隐藏，光标与窗口按钮一并隐藏
- 插入光盘自动进入菜单；光盘信息与外挂字幕收在控制栏的 ⓘ 弹窗中
- 原生 macOS 全屏
- 插入/弹出光盘自动刷新；缺少解密后端或打不开光盘时明确提示原因
- 支持章节切换、±10 秒、进度跳转、音量、静音和菜单导航
- 自动发现用户自行安装的 MakeMKV/libmmbd 解密后端

> [!IMPORTANT]
> Iris 不包含密钥、解密组件、影片、字幕或任何光盘内容。
> 加密光盘需要用户合法安装并激活兼容后端。

## 快捷键

| 操作 | 快捷键 |
|---|---|
| 播放 / 暂停 | `Space` |
| 后退 / 前进 10 秒 | `J` / `L` |
| 静音 | `M` |
| 上一章 / 下一章 | `PageUp` / `PageDown` |
| 停止 | `⌘.` |
| 打开 / 关闭光盘弹出菜单（返回） | `P` / `Delete` |
| 全屏 | `F` |
| 菜单方向 / 播放时快退快进 | 方向键 |
| 激活菜单项目 | `Return` |
| 选择外挂字幕 | `⇧⌘O` |
| 字幕提前 / 延后 0.5 秒 | `G` / `H` |
| 字幕提前 / 延后 5 秒 | `⇧G` / `⇧H` |

## 系统要求

- Apple Silicon Mac
- macOS 26 或更高版本
- Xcode 26+ / Swift 6.2+（仅自行构建时需要）
- Homebrew `libbluray` 1.5+（仅自行构建时需要，Release 已内置）
- 加密商业光盘：用户自行安装的 MakeMKV（可选、不会随本项目分发）

当前版本仅面向 Apple Silicon。Intel Mac 尚未测试。

## 下载

从 [Releases](https://github.com/Zichao-xu/Iris/releases/latest)
下载 `Iris-v<版本>-arm64.zip`，解压后运行应用。libbluray 已打包进
应用，无需再装 Homebrew。

这是未经 Apple 公证的早期预览版。首次启动时，macOS 可能要求你在
**系统设置 → 隐私与安全性** 中确认打开。

插入光盘后会自动识别。若光盘使用 AACS 加密而本机没有可用的解密后端，
播放区会直接说明原因并给出安装 MakeMKV 的入口；装好或激活后点“重新检测”即可。

## 构建

```sh
git clone https://github.com/Zichao-xu/Iris.git
cd Iris
brew install libbluray freetype harfbuzz fribidi
scripts/setup-ass.sh
scripts/setup-vlc.sh
scripts/build-app.sh
open .build/Iris.app
```

`setup-vlc.sh` 会从 VideoLAN 下载官方 Apple Silicon VLC 3.0.23 运行时。
也可以将本地 `VLC.app` 路径作为第一个参数传入。VLC 二进制保存在被 Git
忽略的 `Dependencies/` 中，不会提交到源码仓库。

运行测试：

```sh
swift test
```

物理光盘集成测试默认跳过。要启用它们，可设置：

```sh
export IRIS_TEST_DISC="/Volumes/your-disc"
```

## 架构

| 组件 | 用途 |
|---|---|
| SwiftUI + AppKit | 界面、全屏、输入和视频宿主视图 |
| LibVLC | 解码、菜单导航、音频与视频输出 |
| libass + CoreText + Core Animation | 完整字幕渲染、字体解析及透明字幕层 |
| 本地字幕库 | 字幕与字体资源、内容去重、确认过的光盘关联及校准值 |
| libbluray | 光盘结构、标题、章节及菜单能力探测 |
| MakeMKV / libmmbd | 用户可选安装的 AACS / BD+ 运行时后端 |

## 当前限制

- 字体缺失时会临时替代并提示；还原特效字幕需导入配套字体。HDR 字幕色彩尚未验证。
- 多文件合并需用户确认每份字幕的开始位置；相互冲突的样式、字体附件或不同画幅会拒绝合并。
- 自动匹配只使用已确认的光盘指纹与播放标题；文件名相似仅作为手动选择候选。
- BD-J 菜单取决于 VLC/libbluray 的 Java 运行环境，尚未完整验证
- Release 为临时签名，尚未加入 Developer ID 公证流程
- 目前只发布 Apple Silicon 构建
- 光驱、光盘结构和第三方解密后端的兼容性仍可能存在差异

## 法律与版权

本项目用于播放用户合法拥有的介质，不提供或分发解密密钥、受版权保护的
影音内容或字幕。不同地区对光盘访问与技术保护措施的规定不同，请自行确认
当地法律并遵守光盘及第三方软件许可。

项目源码采用 [MIT License](LICENSE)。第三方组件及其许可见
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 致谢

感谢 [VideoLAN](https://www.videolan.org/) 的 VLC 与 libbluray 项目，以及
所有帮助测试不同光盘、字幕和 macOS 版本的贡献者。

## 字幕模块维护

字幕库保存在 `~/Library/Application Support/Iris/SubtitleLibrary/`。
原字幕与字体为长期资源，`Prepared/` 是可重新生成的 UTF-8/格式转换缓存，最多保留 100 项。
“清除”移除当前播放内容的关联，不删除库中原字幕。导入的字体仅供本软件使用。
ASS/SSA 导出保留原编码与所有非时间字段；提前后时间小于零时拒绝导出，以免截断台词或改变特效起点。

结构边界与验证方式见 [字幕架构](docs/subtitle-architecture.md)。
