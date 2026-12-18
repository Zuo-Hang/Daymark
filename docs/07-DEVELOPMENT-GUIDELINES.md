# 07 · 开发与验证指南

[文档索引](../README.md) · [工程规则](../AGENTS.md) · [变更记录](CHANGELOG.md)

## 如何处理规范冲突

| 维度 | 主要依据 | 发生冲突时 |
| --- | --- | --- |
| 当前行为 | [工程](../Daymark.xcodeproj/project.pbxproj)、[入口](../Daymark/DaymarkApp.swift)、[模型](../Daymark/Core/Journal.swift) 和可复现测试 | 以实际实现描述现状，记录与目标的差距，不把规划写成已实现 |
| 背景与范围 | [愿景](00-VISION.md)、[产品](01-PRODUCT-DESIGN.md)、[路线图](06-ROADMAP.md) | 愿景限制承诺，产品定义体验，路线图决定交付阶段 |
| 数据契约 | [数据模型](03-DATA-MODEL.md) 与后续发布的 schema、迁移及档案样本 | 已发布格式优先保护兼容性。变更先设计版本与回退，不静默改写旧档 |
| 工程和体验 | [架构](02-SYSTEM-ARCHITECTURE.md)、[设计系统](04-DESIGN-SYSTEM.md) | 服务边界按架构，交互与样式按设计系统，差异记录决策 |
| 授权和安全 | [隐私与安全](05-PRIVACY-SECURITY.md) | 冲突未解决前阻止有风险的采集、外发或删除，保留安全的本地路径 |
| 验证 | 下表、未来的测试 target 和执行证据 | 测试证明特定环境中的行为，不能单独改变产品定义 |

发现代码偏离设计时，先记录复现步骤、数据影响与差异，再按任务范围提出代码或规范变更。未经决策保留 TBD。当前没有独立 IDL、迁移目录或生成模型。Info.plist 由源 plist 与工程配置合并生成，修改源定义。未来如引入生成代码，更新源契约后重新生成并审查差异，不手改派生产物。

## 规则追踪矩阵

当前自动检查见 [JournalChecks.swift](../Tests/JournalChecks.swift)，在工程根目录运行 `sh Tests/check.sh`。下表包含后续目标，设备测试尚未执行。

| 规则 | 当前锚点或缺口 | 目标验证 |
| --- | --- | --- |
| R1 离线保存与迁移 | [Journal.load / add](../Daymark/Core/Journal.swift)，旧清单键保留 | 旧数据、损坏数据、低空间和中断升级均不静默重置 |
| R2 原件与推断隔离 | [分段与修订](../Daymark/Core/Processing.swift)、[队列](../Daymark/Features/ProcessingService.swift) | 两次转录加一次人工纠错，原件摘要不变，证据链可查 |
| R3 模型可替换 | [本机适配器](../Daymark/Features/LocalProviders.swift)、[摘要适配器](../Daymark/Core/ChatAPI.swift) | 替换两个模拟实现并禁用模型，原事件仍能读取 |
| R4 明确录音与外发授权 | [VoiceCapture](../Daymark/Features/VoiceCapture.swift)，默认前台，后台逐次授权 | 拒绝、撤权、中断和重启均无隐蔽录音或未授权请求 |
| R5 完整导出与恢复 | [Journal.export / restore](../Daymark/Core/Journal.swift) | 在空库比对 ID、时间、关系和媒体摘要，篡改档案不能覆盖旧库 |
| R6 删除与共享引用 | Journal.delete，每份媒体仅归属一个事件 | 共享媒体不误删，取消后的迟到任务无法重新写回 |
| R9 本机照片分析 | [PhotoAnalyzer](../Daymark/Features/PhotoAnalyzer.swift) 和 [PhotoChecks](../Tests/PhotoChecks.swift) | 自动入队、手动模式、缺模型、拒绝与删除、v6 校验、外部摘要隔离 |
| R20 定位策略 | [采样策略](../Daymark/Core/RoutePoint.swift) · [合成测试](../Tests/SamplingChecks.swift) | 旧设置迁移、分档、充电与低电量、近距离和折返、重传和删除。真机另验撤权、静止重启、后台指示、补点、无运动授权和耗电 |
| R28 Mac 详情看图 | [图片布局](../Daymark/Core/VisualMedia.swift) · [大图弹窗](../Daymark/Features/Timeline.swift) · [合成测试](../Tests/VisualMediaChecks.swift) | 宽窄分栏、长截图与小图等比适配，检查最小尺寸和放大时左上角关闭按钮完整可见，另验双击、点击关闭、Esc 和失焦锁屏 |
| R27 Mac 照片浏览 | [时间线](../Daymark/Features/Timeline.swift) · [外部 AI](../Daymark/Features/PhotoAssistant.swift) · [凭证](../Daymark/Core/ChatAPI.swift) | 浏览不读取摘要密钥，合成配置验证会话复用、拒绝与失效。缩略图横竖图及长截图不裁切；真机另验主动外部 AI 授权与应用锁 |
| R26 Mac 拖入照片 | [主窗口](../DaymarkMac/Desktop.swift) · [图片解码](../Daymark/Core/VisualMedia.swift) · [合成回归](../Tests/VisualMediaChecks.swift) | 文件优先、内联图片、非图片与纯链接拒绝、原件一致性、手动分析不排队。另验 Finder 和照片 App 实拖、锁定、历史日期与未保存编辑器互不干扰 |
| R25 Mac 麦克风与回放 | [采集与增强](../Daymark/Core/AudioDraft.swift) · [合成回归](../Tests/ProcessingChecks.swift) | 输入优先级、弱音与静音、PCM 转换、分段可读、回放限幅、原件不变。真机另验授权、蓝牙切换、拔出、暂停续录和长录 |
| R24 Mac 管理页 | [管理组件](../DaymarkMac/Management.swift) · [页面](../Daymark/Features/DataCenter.swift) | 查看浅色宽窗、深色窄窗、主题选中、空库与非空库按钮、密钥折叠和隐私提示 |
| R23 健康持久化 | [样本与压缩](../Daymark/Core/HealthArchive.swift) · [档案](../Tests/HealthArchiveChecks.swift) · [独立读取](../Tests/verify_health.py) | 事务回滚、扫描续传、关闭授权不外发、去重、删除屏障、加密恢复、旧格式。真机另验授权扩展、撤权、长时间导入、可用空间及 Mac 断连重试 |
| R22 每日健康 | [读取](../Daymark/Features/HealthReader.swift) · [页面](../Daymark/Features/HealthPage.swift) · [测试](../Tests/HealthChecks.swift) | 合成跨夜、重叠、间隙、空样本、夏令时。真机逐项验证签名、选择性授权、撤权、迟到样本、路线单独授权、锁定与解锁刷新 |
| R21 自我独白 | [设置](../Daymark/Features/DataCenter.swift) · [录音](../Daymark/Features/Composer.swift) · [回归](../Tests/JournalChecks.swift) | 十题切换、授权拒绝、提醒开关、原声回听、改名与归档恢复、旧草稿兼容 |
| R19 足迹 | [空间计算](../Daymark/Core/Footprints.swift) · [轨迹测试](../Tests/RouteChecks.swift) | 检查跨日断段、聚类、停留配对、十分钟窗口、过滤、v9 归档与新旧同步协商、四种导出。手动验收切换底图、回放中断、用户确认查询、从记忆返回地图、真实设备导出 |
| R18 每日轨迹 | [采集与地图](../Daymark/Features/DailyRoute.swift) · [轨迹测试](../Tests/RouteChecks.swift) | 验证 03:00 边界、去重、非法点、v8 恢复、旧端兼容、删除。另验拒绝、撤权、锁屏、跨夜、移动停留、双端同步和耗电 |
| R17 手表采集 | [手表](../DaymarkWatch/WatchStore.swift) · [收件箱](../Daymark/Features/WatchInbox.swift) · [合成测试](../Tests/WatchChecks.swift) | 10 条离线、重启、回执、重复、删除、修订、备份往返。配对实机另验 |
| R16 设备同步 | [传输](../Daymark/Core/SyncTransport.swift) · [回环检查](../Tests/SyncChecks.swift) | 验证密钥不匹配、断点、双向合并、审核、损坏拒绝、冲突和删除重启。另验实际双设备发现与重新安装 |
| R15 Mac 主窗口录入 | [桌面导航](../DaymarkMac/Desktop.swift) · [编辑器](../Daymark/Features/Composer.swift) | 四类新建均无附属窗口，切页返回不丢输入，保存后可搜索。另验拍摄、录音中切换限制及取消确认 |
| R14 桌面端 | [Mac 入口](../DaymarkMac/Desktop.swift) · [构建与迁移](../README.md) | 构建两个应用，检查独立沙盒、影像分类、搜索、加密空库恢复、失焦锁定和菜单栏停止。用合成数据验证，设备权限和系统选择器单独验收 |
| R13 影像入口 | [VisualMedia](../Daymark/Core/VisualMedia.swift) · [合成影像测试](../Tests/VisualMediaChecks.swift) | 验证相册照片、现场照片和视频分类、无效数据拒绝、原件一致性及照片任务隔离。真机另验权限、取消、录像收声和相册选择 |
| R8 图片授权 | [发送预览](../Daymark/Features/APISettings.swift) 与 [请求编码](../Daymark/Core/ChatAPI.swift) | 图文、纯图片、仅文字、GPS 移除、拒绝外发及原件保留 |
| R7 一致体验 | [DesignSystem](../Daymark/Design/DesignSystem.swift) | 七种主题即时切换，重启保留，信息流和照片墙可进入同一条详情，长列表首尾操作可见，深浅色、动态字体、VoiceOver、锁屏和加载失败均可辨识 |
| R10 低负担采集（规划） | [分享与授权来源](06-ROADMAP.md#低负担采集候选) | 验证取消、撤权、锁定、离线重试、去重和采集空白 |
| R11 语义检索与关联（规划） | [近期优先级](06-ROADMAP.md#近期优先级) | 比较关键词与同义查询，验证时间边界、确认与拒绝、索引重建及删除 |
| R12 回顾、问答与思想演化（规划） | [跨阶段场景](06-ROADMAP.md#两条贯穿多个阶段的验收场景) | 核对每项论断的证据版本、反例、推测标识和缺失证据时的回答 |

## 换代演练与验收

更换数据库、文件格式、模型或采集载体时，在变更说明中回答一个问题：如果旧 App 明天停止运行，用户凭什么找回原件、解释时间并核实旧结论？以下是验收目标，不能把同版本往返等同于跨代验证。

1. 使用合成样本准备一段含中断的录音、跨时区补记、修订过的决定、两份不同模型解释和一条已删除记录。记录预期数量、关系、原件摘要值、缺失项与允许迁移的范围。
2. 冻结只读副本，记录档案版本、生成日期和转换步骤。迁移前核对空间、密钥可用性和回退路径。未知必需字段、损坏原件或未经授权的数据应单列，禁止静默丢弃。
3. 在没有旧 App、旧数据库、模型账号和网络的环境中读取导出。抽取并播放媒体，核对原件字节、时间精度、来源、修订顺序、关联关系与本人确认状态。
4. 在获得授权的固定输入上重算，保留新旧结果及各自时间与来源。检查原件摘要值不变，新旧解释可分别撤销，更新索引后仍能定位证据。
5. 模拟断电、错误密码、服务停用、授权撤销与旧备份回灌。核对失败后原库仍可用，没有自动外发、任务复活或静默恢复已删除内容。
6. 留存验收表，逐项注明样本版本、目标环境、预期值、实测差异、不可逆损失、回退结果与未验证项。历史时间或材料无法恢复时标为未知。

已有检查见 [存储测试](../Tests/JournalChecks.swift)、[整理测试](../Tests/ProcessingChecks.swift) 和 [生活测试](../Tests/LifeChecks.swift)。这些测试使用合成数据，尚不能证明跨厂商或跨年代兼容。

## 开发与验证顺序

1. 确认范围、受影响规则和版本。优先在现有 target 中完成最小可验证改动，给持久化、权限和 Provider 留出可替换边界。
2. 数据变更先准备合成的旧版、缺件、重复、跨日和中文样本。演练副本升级、校验失败、回退与独立读取。禁止用真实私人素材做测试夹具。
3. 在完整 Xcode 环境从工程根目录执行以下检查。先确认 scheme 和可用模拟器，再选择实际目标。当前没有测试 target，后续需建立并加入测试方案。

   ```sh
   xcodebuild -list -project Daymark.xcodeproj
   xcrun simctl list devices available
   xcodebuild -project Daymark.xcodeproj -scheme Daymark -destination 'generic/platform=iOS Simulator' build
   ```
4. 功能变更执行相关构建、单元测试和集成测试。录音、锁屏、权限与文件保护补充真机验证。记录系统、设备、命令和失败原因，未执行项单列。
5. 纯文档变更检查相对链接、术语、当前状态和文件范围。重大架构决策同步修改对应章节与变更记录。

## 同步集成测试

`sh Tests/check.sh` 的同步测试仅使用回环连接。需要实际检查 Bonjour 时，在已授权的本地网络运行以下命令。测试使用临时随机服务名、随机密钥和独立合成资料库，不连接正式 Daymark 服务。

```sh
testdir=$(mktemp -d)
swiftc Daymark/Core/*.swift Shared/WatchBridge/*.swift Tests/Integration/BonjourCheck.swift -o "$testdir/check-bonjour"
"$testdir/check-bonjour"
```

## 非平凡变更模板

在变更说明中填写以下项目。涉及跨版本行为时将长期决策写回对应文档。

```text
日期、阶段、关联规则和文档
用户场景与当前行为
目标行为与明确排除项
方案、备选方案及取舍
数据版本、迁移、导出、恢复与回退
权限、外发、保留和删除影响
修改文件与测试锚点
验证环境、结果、未覆盖项及 TBD
```

## 评审清单

- [ ] 任务范围与阶段一致，无无关重构或未经批准的外部服务。
- [ ] 原始性、时间性、可追溯性、可迁移性、可重计算性、自主控制权逐项核对，说明不适用项与不可逆损失。
- [ ] 原件可读，推断可追溯，模型可替换，撤权后任务不会继续外发。
- [ ] 数据变更覆盖旧版迁移、失败回退、导出恢复与删除。
- [ ] 页面使用公共令牌，录音状态和停止控制可访问。
- [ ] 相关构建与测试结果已记录，未执行项已说明。
- [ ] 规范、追踪矩阵、待决策项及变更记录同步更新。

## V0.2–V0.3 设备验收待办

- [ ] 断网转录、系统不支持的语言、拒绝识别授权、后台暂停及分段重试。确认失败不外发原声。
- [ ] 使用合成材料和专用测试账号核对目标域名、发送预览、接口错误、取消及密钥删除。确认档案没有凭证。
- [ ] 订单截图误识别时能逐行纠错，未选商品不入库。验收到期提醒、拒绝通知、完成扣减和删除回退。
- [ ] 从菜谱派生新版本后，回到旧烹饪会话核对当时做法。核对照片、语音、评分和思想关联的导出恢复。

## V0.1.3 设备验收待办

- [ ] 日、周、月切换时，月末、跨年、夏令时日期与记录标记一致。点选日期后只显示当天事件。
- [ ] 拒绝摄像头权限仍可写字。取消拍摄不创建空事件。快门只保存一次，拍照和照片页均保留说明与日期，烹饪会话自动关联。拍照、视频播放、文件另存与删除逐项核对。
- [ ] 开启应用锁后分别从详情、编辑弹窗和录音页切出，返回前不泄露内容。验证失败保持锁定，锁定时可停止录音。
- [ ] 从合成测试库加密导出，在另一台空设备错误密码恢复失败后，用正确密码恢复并对比历史和媒体。不得清空真实资料库做测试。

## V0.1 设备验收待办

- [ ] 全新安装不请求权限，断网补录中文并重启，按日期、关键词和类型查到同一事件。
- [ ] 拒绝麦克风后仍能写字。授权后录音、暂停、继续、停止、保存和回放，真机验证默认退后台停止、电话中断停止、授权后锁屏超过 5 分钟可分段、锁屏停止有效、实时活动拒绝或消失时不在后台采音。
- [ ] 强退并重开，未自动采音。核对草稿恢复、损坏尾段保留、片段选择播放及草稿单独删除。
- [ ] 用上一版本生成含媒体的库，升级后核对 ID、发生时间和摘要，修订两次并检查历史，再跨设备导出恢复。
- [ ] 取消系统选择器不增加记录，竖拍照片方向正确。空间不足时提示失败，保存失败仍可重试。
- [ ] 仅用合成样本导出到本机，在另一个空测试容器恢复并逐项回放。非空库拒绝恢复，旧清单键不变。
- [ ] 删除后检查时间线、记忆、磁盘和新导出，核对应用切换预览及深浅色、大字号和 VoiceOver。

## V0.4 真机验证

- [ ] 在不支持系统模型的设备离线拍摄，验证 OCR、分类、相似检索及拒绝后标签计数。手动模式不产生自动任务。
- [ ] 支持系统多模态的设备检查模型未就绪、关闭、生成成功与失败；确认无自动外发。核对设置中七个小色点与点击区域。

## V0.4.1 外部照片分析

R4 验收补充见 [PhotoAssistant](../Daymark/Features/PhotoAssistant.swift) 与 [ProcessingChecks](../Tests/ProcessingChecks.swift)。覆盖图文请求、标签规则、空标签、编辑保存、历史关联和旧版本冲突。模拟器用合成图和模拟响应检查预览及结果页，真机手势、实际供应商和计费路径需另验。

## V0.4.2 多音轨录音

R4 多音轨验收见 [ScreenAudio](../Daymark/Features/ScreenAudio.swift) 和 [ProcessingChecks](../Tests/ProcessingChecks.swift)。已验证合成采样写入、错位混音与 v7 往返。真机待验系统授权与取消、后台切换、耳机、两路静音、系统停止和三轨回放。

## R17 手表真机验收

1. 用独立测试资料库和合成内容，在 Series 8 GPS 确认首次授权、拒绝录音仍可标记、开始和停止反馈、落腕与来电中断、5 分钟上限、低空间及重启后的草稿状态。
2. 未绑定时离线采 10 条，至少一条录音。关闭再打开手表应用，核对数量。首次确认后断开手机再采集。重连并前台解锁手机，逐条对时间、时区、音频、转录开关和回执。重复点重试不重复入库。
3. 暂停、切换手机、手机锁定、回执丢失和入库前断电分别验证。手机删除后重发不得复活。验收后清理测试记录。配对传输和录音未在真机验证前不用于唯一副本。
