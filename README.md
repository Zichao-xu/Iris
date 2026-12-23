<p align="center">
  <img src="docs/Iris-Black.png" width="210" alt="Iris icon">
</p>

<h1 align="center">Iris</h1>

<p align="center">
  <strong>Your Blu-rays, with their original menus.</strong>
</p>

<p align="center">
  Iris 是一款面向电脑、手机和电视的蓝光原盘播放器。<br>
  从原盘菜单选集、跳章、看花絮，再配上你喜欢的双语字幕。
</p>

<p align="center">
  <a href="#下载">下载</a> ·
  <a href="#功能">功能</a> ·
  <a href="#快捷键">快捷键</a> ·
  <a href="#构建">构建</a> ·
  <a href="#法律与版权">法律与版权</a>
</p>

<p align="center">
  <a href="https://github.com/Zichao-xu/Iris/releases"><img alt="GitHub release" src="https://img.shields.io/github/v/release/Zichao-xu/Iris?display_name=tag&style=flat-square"></a>
  <a href="LICENSE"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-3da639?style=flat-square"></a>
</p>

---

<p align="center"><img src="docs/iphone-menu.png" width="100%" alt="Iris on iPhone with a Blu-ray disc menu"></p>

<p align="center"><img src="docs/showcase.png" width="100%" alt="Iris on macOS with Japanese and Chinese subtitles"></p>

## 功能

- **原盘菜单**　在蓝光原有的 HDMV 菜单里选集、看花絮。光盘支持弹出菜单时，播放中也能直接换集。
- **直连 NAS**　手机通过 WebDAV 打开 NAS 上的蓝光原盘目录，无需电脑中转。
- **章节导航**　按章节跳转到想看的片段，也可以拖动进度条，或快进、快退 10 秒。
- **外挂字幕**　载入 SRT、ASS 或 SSA 字幕，支持双语显示。对白和画面对不上时，可以边看边调时间差。

## macOS 版

### 下载

从 [GitHub Releases](https://github.com/Zichao-xu/Iris/releases/latest) 下载适用于 Apple Silicon Mac 的压缩包，解压后打开应用。需要 macOS 26 或更高版本，应用已内置 libbluray。

[v0.3.1](https://github.com/Zichao-xu/Iris/releases/tag/v0.3.1) 使用原名 BD Menu Player，下载文件为 `BDMenuPlayer-v0.3.1-arm64.zip`。该版本未经 Apple 公证，首次打开时，macOS 可能要求你在 **系统设置 → 隐私与安全性** 中确认。

### 播放与字幕

插入光盘后，Iris 会识别光盘并进入菜单。移动鼠标可唤出播放控制栏，打开 ⓘ 查看光盘信息、选择字幕或调整同步。鼠标移出窗口或静止 2 秒后，控制栏会自动隐藏。

Mac 版通过 LibVLC 和 VideoToolbox 进行硬件辅助播放，支持原生全屏。光盘无法打开时，播放区会显示原因。

#### [源码版字幕功能](RELEASE_NOTES.md)

- 用 libass 还原 ASS/SSA 的字体、排版、动画和卡拉 OK 特效。
- 将字幕和配套字体保存在本地。重新打开同一版本的光盘并选择同一标题时，自动恢复已确认的字幕与时间差。
- 按章节衔接分集字幕。校准后可以另存副本，保留原文件和特效。

> [!IMPORTANT]
> Iris 不包含密钥、解密组件、影片、字幕或任何光盘内容。
> 加密光盘需要用户合法安装并激活兼容后端。

### 快捷键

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

### 构建

构建环境为 Apple Silicon Mac、macOS 26+、Xcode 26+ 和 Swift 6.2+。请通过 Homebrew 安装 下列依赖，其中 libbluray 需要 1.5 或更高版本。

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

使用以下命令运行测试。

```sh
swift test
```

物理光盘集成测试默认跳过。要启用测试，请先将环境变量设为光盘挂载路径。

```sh
export IRIS_TEST_DISC="/Volumes/your-disc"
```

### 架构

| 组件 | 用途 |
|---|---|
| SwiftUI + AppKit | 界面、全屏、输入和视频宿主视图 |
| LibVLC | 解码、菜单导航、音频与视频输出 |
| libass + CoreText + Core Animation | 完整字幕渲染、字体解析及透明字幕层 |
| 本地字幕库 | 字幕与字体资源、内容去重、确认过的光盘关联及校准值 |
| libbluray | 光盘结构、标题、章节及菜单能力探测 |
| MakeMKV / libmmbd | 用户可选安装的 AACS / BD+ 运行时后端 |

### 兼容性

- 字体缺失时会临时替代并提示；还原特效字幕需导入配套字体。HDR 字幕色彩尚未验证。
- 多文件合并需用户确认每份字幕的开始位置；相互冲突的样式、字体附件或不同画幅会拒绝合并。
- 自动匹配只使用已确认的光盘指纹与播放标题；文件名相似仅作为手动选择候选。
- BD-J 菜单取决于 VLC/libbluray 的 Java 运行环境，尚未完整验证
- 光驱、光盘结构和第三方解密后端的兼容性仍可能存在差异

### 字幕模块维护

字幕库保存在 `~/Library/Application Support/Iris/SubtitleLibrary/`。
原字幕与字体为长期资源，`Prepared/` 是可重新生成的 UTF-8/格式转换缓存，最多保留 100 项。
“清除”移除当前播放内容的关联，不删除库中原字幕。导入的字体仅供本软件使用。
ASS/SSA 导出保留原编码与所有非时间字段；提前后时间小于零时拒绝导出，以免截断台词或改变特效起点。

结构边界与验证方式见 [字幕架构](docs/subtitle-architecture.md)。

## 法律与版权

本项目用于播放用户合法拥有的介质，不提供或分发解密密钥、受版权保护的
影音内容或字幕。不同地区对光盘访问与技术保护措施的规定不同，请自行确认
当地法律并遵守光盘及第三方软件许可。

项目源码采用 [MIT License](LICENSE)。第三方组件及其许可见
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 致谢

感谢 [VideoLAN](https://www.videolan.org/) 的 VLC 与 libbluray 项目，以及
所有帮助测试不同光盘、字幕和 macOS 版本的贡献者。
