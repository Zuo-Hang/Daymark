<h1 align="center">
  <img src="docs/daymark.svg" width="100%" alt="Daymark · 把今天，留给未来的自己。">
</h1>

<p align="center">
  <strong>个人生命档案</strong>　·　iPhone &amp; iPad　·　Mac　·　Apple Watch
  <br>
  <sub>v0.7.2 开发版　 /　 SwiftUI　 /　 本地优先　 /　 无需账号</sub>
</p>

<p align="center">
  <a href="#记录与回看">功能</a>　·　<a href="#快速开始">快速开始</a>　·　<a href="docs/GUIDE.md">使用指南</a>　·　<a href="docs/06-ROADMAP.md">路线图</a>　·　<a href="#文档索引">文档</a>
</p>

## 十年后，还能听见今天的自己

一张照片能留下窗外的风景。一段录音能留下你做决定前的犹豫。把它们放回同一天的时间线，未来的你就有机会记起，那时为什么会走到这里。

**Daymark** 是个体生命连续性工程（ILCE）的第一代个人记录应用。你可以在手表上标记一个瞬间，在手机上记录声音、影像和足迹，再回到 Mac 上翻阅。原件、模型的解释和你后来的修正分别保留。

> 允许每一代系统被淘汰，但尽可能让每一代系统积累的生命数据都能被下一代继承。

| [![Mac 影像浏览，左侧选择记录，右侧查看照片原件](docs/mac-preview.png)](docs/mac-preview.png) | [![Mac 每日轨迹地图与按时间排列的采样点](docs/daily-route-preview.png)](docs/daily-route-preview.png) |
| :---: | :---: |
| **影像** · 回到拍照的那一刻 | **足迹** · 沿时间回看走过的地方 |

<p align="center"><sub>Mac 开发版截图 · 使用合成数据 · 点击可查看大图</sub></p>

## 记录与回看

| 想做的事 | 在 Daymark 里 |
| --- | --- |
| **记下当下** | 在时间线点「＋」，写文字、拍照、录像、录音或导入文件。按日、周、月回看。 |
| **找回一个细节** | 从正文、转录、照片文字和标签搜索，查看相似影像，回到原件核对本机分析。 |
| **看看今天去了哪里** | 授权后由手机采样，在地图上按时间回放，查看停留区域和附近记录。采样点之间的连线仅表示大致走向。 |
| **给未来的自己留一段话** | 在「设置 → 自我独白」打开十个问题，自由跳题、停顿。可选择半年或一年提醒，再回来听从前的答案。 |
| **保存健康历史** | 在 iPhone「每日健康」选择归档全部可读历史，按需保存训练路线。两端分别开启后可同步到 Mac。[健康档案与恢复](docs/GUIDE.md#健康档案) |
| **带走整份档案** | 导出可独立读取的 JSON，或创建加密备份。足迹也可以单独导出为 GPX、GeoJSON、KML 和 CSV。 |

### 数据留在哪里

- **设备上**　无需配置 AI 接口就能记录。照片默认在本机分析，可选设备端语音转录。位置默认关闭，录音由你手动开始。
- **自己的设备之间**　首次授权后，手机与 Mac 可在同一局域网双向同步。Apple Watch 通过配对的 iPhone 传回记录。[连接设备](docs/GUIDE.md#局域网自动同步)
- **外部 AI**　仅在手动触发时发送。照片详情的星光按钮单击可预览，**双击会直接发送照片副本、说明和提示词**，服务商可能收费。[查看发送范围](docs/GUIDE.md#外部照片分析)

> [!IMPORTANT]
> 当前为开发版。同步设备上的副本需分别删除。请另存加密备份并验证恢复，备份只可恢复到空库。明文 JSON 包含已归档的健康样本及训练路线，单独导出的媒体和轨迹也可能含私人信息。

## 快速开始

在 Mac 上用完整的 Xcode 打开 [Daymark.xcodeproj](Daymark.xcodeproj)，选中对应方案和运行设备，按 **⌘R**。第一次体验建议使用 iPhone 模拟器和合成记录。

| 设备 | 最低系统 | Xcode 方案 | 适合体验 |
| --- | --- | --- | --- |
| iPhone、iPad | iOS / iPadOS 17 | `Daymark` | 时间线、影像、录音、记忆搜索 |
| Mac | macOS 15 | `DaymarkMac` | 主窗口录入、回看、管理和备份 |
| Apple Watch | watchOS 10 | `DaymarkWatch` | 随手录音、标记当下、传回手机 |

真机安装前请配置自己的开发团队和应用标识。部分功能依赖更高系统版本、设备能力及授权。手表配对、后台录音和全天定位仍需真机验证。[安装与权限](docs/GUIDE.md#打开与验证) · [设备验收清单](docs/07-DEVELOPMENT-GUIDELINES.md)

在项目根目录执行合成数据测试，无需接入个人资料库。

```sh
sh Tests/check.sh
```

## 工程与演进

SwiftUI 界面通过共享服务读写本地 SQLite 和独立媒体文件。Vision、Speech 和可用的系统模型承担本机分析。更换分析方式时，仍可从原件重新开始。

近期优先验证原件完整性和跨版本恢复，再推进系统分享入口、本地语义检索和跨记录关联。长期人格研究仍处于探索阶段。

[代码导航](docs/GUIDE.md#代码导航) · [近期优先级](docs/06-ROADMAP.md#近期优先级) · [变更记录](docs/CHANGELOG.md)

## 文档索引

| 文档 | 回答的问题 |
| --- | --- |
| [00 · 愿景](docs/00-VISION.md) | 为什么长期保存，研究边界在哪里？ |
| [01 · 产品设计](docs/01-PRODUCT-DESIGN.md) | 怎样记录、回看、修正和管理一次经历？ |
| [02 · 系统架构](docs/02-SYSTEM-ARCHITECTURE.md) | 页面、服务、存储和模型如何协作？ |
| [03 · 数据模型](docs/03-DATA-MODEL.md) | 怎样追踪原件、推断、历史版本和可迁移档案？ |
| [04 · 设计系统](docs/04-DESIGN-SYSTEM.md) | 如何组织导航、组件、视觉与无障碍状态？ |
| [05 · 隐私与安全](docs/05-PRIVACY-SECURITY.md) | 哪些行为需要授权，如何备份、恢复和删除？ |
| [06 · 路线图](docs/06-ROADMAP.md) | 各阶段交付什么，如何验收，哪些决策待定？ |
| [07 · 开发指南](docs/07-DEVELOPMENT-GUIDELINES.md) | 如何追踪需求、评审修改与验证结果？ |
| [变更记录](docs/CHANGELOG.md) | 哪些内容已经变更？ |
| [AGENTS.md](AGENTS.md) | 在本项目中工作必须遵守哪些规则？ |

除明确标注的现状外，设计文档均描述目标行为。TBD 表示尚未决定，示例字段和流程不构成已发布的兼容性承诺。

<p align="center"><img src="Daymark/Assets.xcassets/AppIcon.appiconset/Icon.png" width="52" alt="Daymark"><br><sub>Daymark　·　个人生命档案</sub></p>
