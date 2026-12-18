# Jellyfin 媒体库与播放器 · 设计规格与实施计划

> 状态：**第一期（M1–M4）与第二期（M5 本地硬件加速与 Direct Play）均已实现** · 对应可交互概念原型：[jellyfin-library-prototype.html](jellyfin-library-prototype.html)  
> 视觉令牌与外壳遵循：[01 通用标准](ui-redesign/01-foundations.md) · [02 程序外壳](ui-redesign/02-shell.md) · [03 浏览与详情](ui-redesign/03-browse.md)

---

## 一、定位调整与总体架构

### 1.1 边界划分
当前应用在「文件（Files）」分区提供纯本地的文件夹浏览、AI 整理规划与元数据 NFO/图片刮削写盘。本次重新规划「媒体库（Library）」分区，采用**类似 Infuse 的 Jellyfin 客户端架构**：

- **「文件」分区不变**：继续保持纯本地文件系统操作，不依赖服务器连接。
- **「媒体库」分区升级为 Jellyfin 客户端**：连接到一个已在运行的 Jellyfin 服务器，负责媒体发现、海报墙浏览、详情展示与在线播放。
- **低耦合共存**：新增独立的 `lib/services/jellyfin/` 与 `lib/widgets/library/` 子系统，不污染 `FileBrowserService`、`OrganizePlan` 或 `ScrapeService`。
- **对现有约束的影响**（实施时需同步更新 [AGENTS.md](../../AGENTS.md) 与 [agent-invariants.md](../architecture/agent-invariants.md)）：
  - 原 `AGENTS.md` 中的「不连接 Jellyfin 服务器、无 API 客户端或认证」仅适用于文件整理/刮削管线；新增的 Jellyfin 媒体库子系统拥有独立的只读浏览 + 播放会话 API 客户端（允许写入的是用户观看状态 `Played`/`Favorite` 与播放进度上报，不触碰媒体磁盘文件）。
  - `media_kit` 的使用范围由「仅本地预览对话框」扩展为「本地预览对话框 + 媒体库播放器」。

### 1.2 目录结构（按 feature 组织）
```text
lib/
├── services/jellyfin/
│   ├── jellyfin_models.dart              # 手写 JSON 模型（无 freezed/build_runner）
│   ├── jellyfin_client.dart              # 纯 HTTP 客户端与 MediaBrowser 鉴权头封装
│   ├── jellyfin_auth_service.dart        # ChangeNotifier: 服务器管理、探测、双认证、Token 校验
│   ├── jellyfin_library_service.dart     # ChangeNotifier: 视图、首页聚合、分页网格、详情与图片 URL
│   ├── jellyfin_stream_proxy.dart        # 后台 Isolate 本地 HTTPS 回环代理（BoringSSL / Range / m3u8 重写）
│   └── jellyfin_playback_controller.dart # ChangeNotifier: 两期播放策略、分段队列、音轨/字幕、进度心跳
├── widgets/library/
│   ├── library_shell.dart                # 媒体库分区主容器（未连接引导态 / 已连接主界面）
│   ├── library_sidebar.dart              # 244px 侧栏：发现、媒体库视图、收藏、底部服务器状态卡
│   ├── library_home_view.dart            # 类 Infuse 首页：Hero 横幅 + 继续观看 + 接下来看 + 最近添加
│   ├── library_grid_view.dart            # 分类海报墙：筛选 Chips、排序、分页加载、网格/列表切换
│   ├── media_detail_screen.dart          # 电影 / 剧集 / 合集详情页（AppPageRoute + SecondaryTitleBar）
│   ├── jellyfin_player_screen.dart       # 独立全页播放器（基于 media_kit + 类 Infuse 悬浮 HUD）
│   ├── jellyfin_connect_dialog.dart      # 连接与双模式认证弹窗（GlassDialogSurface）
│   └── library_cards.dart                # 16:9 剧照卡、2:3 海报卡、技术规格徽标、分集行
└── widgets/settings/
    └── settings_jellyfin_section.dart    # 设置 → Jellyfin：服务器管理、默认码率、解码模式
```

测试路径按 `test/` 镜像 `lib/` 的约定同步落盘（使用 Mock HTTP Client，不依赖真实 Jellyfin 服务器）。

---

## 二、持久化与数据模型

### 2.1 本地存储 `<appSupport>/jellyfin_servers.json`
参照 `ai_profiles.json` 与 `config.json` 分离的原则，凭据与服务器配置独立存储，避免在设置页拖动滑块时频繁重写 Token：

```json
{
  "v": 1,
  "deviceId": "8f3c6a12-4b9d-4e7a-9c12-6a8f10d3e211",
  "activeServerId": "srv_9c01f...",
  "servers": [
    {
      "id": "srv_9c01f...",
      "serverId": "jellyfin-server-guid",
      "name": "Home Media Server",
      "baseUrl": "https://jf.example.com:8920",
      "userId": "u12345...",
      "username": "reine",
      "accessToken": "opaque-token-string",
      "lastConnectedAt": "2026-12-18T16:30:00Z"
    }
  ],
  "playback": {
    "decodeMode": "localHardware",
    "maxStreamingBitrate": 20000000,
    "autoPlayNextEpisode": true,
    "autoPlayNextPart": true
  }
}
```

- **`deviceId` 持久化**：首次初始化时生成并保存唯一 UUID，避免每次重启在 Jellyfin 管理后台的「设备」列表产生大量重复设备条目。
- **单/多服务器兼容**：数据结构天然支持 `servers` 数组，第一期 UI 默认展示当前激活服务器并支持切换/重新配置/移除。

### 2.2 核心模型（`jellyfin_models.dart`，手写 `fromJson` / `toJson`）
- `JellyfinPublicSystemInfo`：`id`、`serverName`、`version`、`startupWizardCompleted`。
- `JellyfinQuickConnectState`：`secret`、`code`、`authenticated`、`dateAdded`。
- `JellyfinUser`：`id`、`name`、`primaryImageTag`。
- `JellyfinView`：`id`、`name`、`collectionType`（`movies` / `tvshows` / `musicvideos` / `boxsets` / `mixed`）、`imageTags`。
- `JellyfinItem`：`id`、`name`、`originalTitle`、`type`（`Movie` / `Series` / `Season` / `Episode` / `BoxSet` / `Video`）、`overview`、`productionYear`、`officialRating`、`communityRating`、`runTimeTicks`、`genres`、`studios`、`people`、`chapters`、`partCount`、`seriesId`、`seriesName`、`seasonId`、`parentIndexNumber`、`indexNumber`、`userData`（`playbackPositionTicks`、`playedPercentage`、`played`、`isFavorite`、`unplayedItemCount`）、`imageTags`、`backdropImageTags`、`mediaSources`。
- `JellyfinMediaSource`：`id`、`name`、`path`、`container`、`size`、`bitrate`、`supportsDirectPlay`、`supportsDirectStream`、`supportsTranscoding`、`transcodingUrl`、`mediaStreams`。
- `JellyfinMediaStream`：`index`、`type`（`Video` / `Audio` / `Subtitle`）、`codec`、`displayTitle`、`language`、`title`、`isDefault`、`isForced`、`isExternal`、`deliveryMethod`、`deliveryUrl`、`width`、`height`、`videoRange` / `videoRangeType`（SDR/HDR10/DolbyVision）、`channels`、`channelLayout`。
- `JellyfinChapter`：`startPositionTicks`、`name`、`imageTag`。
- `JellyfinPlaybackInfo`：`playSessionId`、`mediaSources`。

---

## 三、服务器配置与双模式认证协议

### 3.1 统一请求头与安全规则
所有请求通过 `JellyfinClient` 发送，统一注入：
```http
Authorization: MediaBrowser Client="Jellyfin Media Management Tool", Device="<OS>", DeviceId="<deviceId>", Version="1.4.0"
```
已登录会话追加 `, Token="<accessToken>"`。
- **异常脱敏**：绝不将完整 URL（可能带 `api_key` 或内网拓扑）或原始 `Authorization` 头写入 UI Toast 或错误日志。
- **可取消性**：搜索/详情/轮询请求支持显式取消（参考 `AiCancelToken` 关闭独立 `http.Client` 或中止轮询循环）。

### 3.2 连接探测流程
用户输入服务器地址后进行标准化（自动去除尾部 `/`；未写协议时提示/默认尝试 `http://` 或补全端口）：
1. `GET /System/Info/Public`（超时 8 秒）：验证可达性与是否为有效 Jellyfin 实例，返回 `ServerName`、`Version`、`Id`。
2. `GET /QuickConnect/Enabled`：返回布尔值，决定弹窗中「认证码登录」Tab 是否可用；若服务器未启用 Quick Connect，保留 Tab 并给出明确说明引导切至用户名密码登录。

### 3.3 双登录方式
#### 方式 A：认证码登录（Quick Connect）
```text
[点击"获取认证码"]
   │
   ▼ POST /QuickConnect/Initiate
[展示 6 位等宽认证码 + 复制按钮 + 等待中动效]
   │
   ▼ 每 2.5s 轮询 GET /QuickConnect/Connect?secret={secret}
   ├─ Authenticated == false ──▶ 继续等待（支持取消/刷新换新码）
   │
   ▼ Authenticated == true
   │ POST /Users/AuthenticateWithQuickConnect {"Secret": secret}
[保存 AccessToken + UserInfo → 关闭弹窗 → 加载媒体库]
```

#### 方式 B：用户名 + 密码登录
- 表单校验非空用户名后调用 `POST /Users/AuthenticateByName`，Body：`{"Username": "...", "Pw": "..."}`。
- 状态码处理：
  - `200`：保存 `AccessToken`、`User`，进入媒体库。
  - `401`：提示「用户名或密码错误」。
  - 网络/TLS 异常：友好区分连接超时、主机不可达或自签名证书错误。

### 3.4 启动校验与登出
- 切入「媒体库」分区或应用启动后后台异步调用 `GET /Users/Me` 验证现有 Token。若返回 `401`，将当前服务器标记为「会话已过期」，保留地址信息并在媒体库顶部或引导页提供「重新登录」入口。
- 退出登录时调用 `POST /Sessions/Logout` 并清除本地 `accessToken`。

---

## 四、类 Infuse 界面与交互设计

严格遵循 [01 通用标准](ui-redesign/01-foundations.md)、[02 程序外壳](ui-redesign/02-shell.md) 与 [设计令牌](../../lib/theme/design_tokens.dart)：
- **全套令牌驱动**：不出现硬编码颜色、圆角或时长，同时适配深色/浅色主题与用户自定义强调色。
- **玻璃渲染性能护栏**（遵循 [agent-invariants.md](../architecture/agent-invariants.md#L136-L137)）：动态海报墙与背景图不放入 `BakedBackdropScope` 模糊采样层之下；详情页 Backdrop 使用透明到窗口底色的梯度暗幕（Gradient Scrim）融合，避免每帧触发背景重烘焙。

### 4.1 整体骨架（48 顶栏 / 244 侧栏 / flex 主区 / 28 状态栏）
- **48px 统一顶栏**：切至「媒体库」分区时，顶栏搜索框即时切换为媒体库全局搜索（`GET /Users/{userId}/Items?SearchTerm=...&Recursive=true`）；右侧动作区新增「服务器切换/状态」快捷入口或刷新按钮。
- **244px 媒体库侧栏**（`< 1180` 折叠为 64px 图标栏）：
  - **导航分组**：`发现首页`
  - **媒体库分组**：动态渲染 `GET /Users/{userId}/Views`（过滤/归类常见视图：电影、剧集、动漫、合集、音乐视频）
  - **我的分组**：`继续观看` / `我的收藏`
  - **底部固定服务器状态卡**（对齐 Files 侧栏底部的 AI 状态卡）：8px 在线圆点（`#5fd3bc`）+ 服务器名 + 当前用户名 + 版本号，点击可打开连接/切换弹窗。
- **未连接引导态**：复刻 `03-browse.md` 3.3 拖入空状态视觉中心语言（居中虚线光晕卡 + Jellyfin 品牌图标 + 「连接 Jellyfin 服务器」主按钮 + 配置说明），点击直接打开认证弹窗。

### 4.2 发现首页（Discover Home）
1. **Hero 精选横幅**（高 340–380px）：轮播展示 3–5 部最近入库或继续观看影片，含 Backdrop + 暗幕 + Logo/标题 + 年份/分级/评分/时长 + 「▶ 播放 / 继续播放」「查看详情」+ 右下轮播指示点。
2. **继续观看（Continue Watching）**：`GET /Users/{userId}/Items/Resume`，16:9 宽幅剧照卡 + 底部高亮播放进度条 + 集号（如 `S02·E04`）与剩余时长；支持鼠标悬浮直接点播放。
3. **接下来看（Next Up）**：`GET /Shows/NextUp`，剧集下一集横向轨道。
4. **最近添加（Recently Added）**：按媒体库视图分组展示 `GET /Users/{userId}/Items/Latest` 2:3 竖版海报轨道。

### 4.3 分类海报墙（Library Grid）
- **页头工具栏**：面包屑 / 库标题 + 总条目数 + **排序下拉**（名称 / 添加时间 / 上映日期 / 评分 / 随机）+ **视图切换段控**（海报网格 / 列表）+ 刷新按钮。
- **筛选 Chips**：`全部` / `未观看` / `已观看` / `收藏` / 类型筛选下拉（Genres 来自 `GET /Genres?ParentId=...`）。
- **自适应海报墙**：`minmax(148px, 1fr)` 响应式列宽，2:3 圆角 10px 海报卡；右上角评分角标、左上角未看圆点/未看集数徽标、底部播放进度条；支持滚到底部分页加载（`StartIndex` + `Limit=60`）。
- **图片尺寸与缓存优化**：构造 `/Items/{id}/Images/Primary?maxWidth=400&quality=85`（Backdrop 用 `maxWidth=1280`），避免拉取原图导致内存暴涨。

### 4.4 详情页（Movie / Series / BoxSet Detail）
通过 `AppPageRoute` 推入全页（带 `SecondaryTitleBar` 返回主界面）：
- **顶部 Backdrop 区**：380px 高度背景图 + 双向暗幕渐变。
- **主体两栏**：左侧 230px `2:3` 海报；右侧展示标题、原名、年份、分级、时长、社区评分、类型 Chips、简介。
- **操作栏**：主按钮「▶ 播放 / 继续播放」、**版本选择器**（存在多个 `MediaSources` 时显示）、已看标记切换（`POST/DELETE /Users/{userId}/PlayedItems/{id}`）、收藏切换（`POST/DELETE /Users/{userId}/FavoriteItems/{id}`）。
- **Infuse 风格技术规格徽标条**：自动提取当前选中版本的 `MediaStreams`，展示分辨率（`4K` / `1080p`）、视频编码（`HEVC` / `AV1` / `H.264`）、动态范围（`HDR10` / `Dolby Vision`）、音频规格（`TrueHD 7.1` / `EAC3 5.1` / `AAC`）、字幕标签。
- **组织扩展区**：
  - **分段条（Parts）**：若 `partCount > 1`，展示 `Part 1 / Part 2 ...` 卡片列表与各自进度，支持点选指定 Part 起播。
  - **剧集季/集列表**：季分段 Tab（含 `Specials` / Season 0）+ 分集表（16:9 剧照、集号、标题、时长、进度条、已看状态，点击整行播放）。
  - **花絮（SpecialFeatures）**：横向展示花絮/预告片/删减片段。
  - **演职员与相似推荐**：横向头像条与相似影片推荐。

---

## 五、视频组织方式、音轨字幕与两期播放架构

### 5.1 Jellyfin 组织方式支持矩阵
| 组织形态 | API 数据来源 | 交互与播放行为 |
|---|---|---|
| **分 Part / 分段**（`-cd1/-cd2`, `-part1/-part2`） | `item.partCount > 1` 时请求 `GET /Videos/{id}/AdditionalParts?userId=...` | 汇总为有序 `[主Part, 附加Part...]` 队列；详情页展示分段卡；播放一段结束后自动无缝衔接下一分段；独立上报每个 Part 的进度，续播自动从上次未看完的 Part 恢复 |
| **多版本**（Multi-Version） | `PlaybackInfo` / `item.mediaSources[]` | 详情页与播放器控制条均可切换版本；播放中切换时保留当前时间点 `StartTimeTicks` 重启流 |
| **剧集季 / 特别篇** | `GET /Shows/{id}/Seasons` & `GET /Shows/{id}/Episodes` | 季 Tab 展示含 Season 0 特别篇；单集临近结束或播完时弹出「即将播放下一集」倒计时浮层（支持取消/立即播放） |
| **花絮 / 附加内容** | `GET /Users/{userId}/Items/{id}/SpecialFeatures` | 详情页独立区块展示，点击直接进入播放器 |
| **章节（Chapters）** | `item.chapters[]` | 播放器进度条绘制章节分割点，悬浮显示章节名，章节面板一键跳转 |

### 5.2 音轨与字幕切换策略
从当前 `MediaSource.mediaStreams` 解析所有 `Audio` 和 `Subtitle` 流：

- **音轨切换**：
  - 展示语言、声道数、编码及 `DisplayTitle`。
  - **第一期（服务端转码）**：切换 `AudioStreamIndex` 时记录当前播放时间戳 `currentTicks`，先关闭并释放旧 `playSessionId` 转码任务，再携带新 `AudioStreamIndex` + `StartTimeTicks` 请求 `PlaybackInfo` 获取新 HLS 流并从原位置续播。
- **字幕切换（分层方案，兼顾零卡顿与全格式兼容）**：
  - **文本字幕（SRT / VTT / ASS / SSA）**：在 `DeviceProfile` 中声明 `SubtitleMethod: External`，直接获取外挂流 URL（`/Videos/{itemId}/{mediaSourceId}/Subtitles/{index}/Stream.vtt` 或 `.ass`），在 `media_kit` 中调用 `player.setSubtitleTrack(SubtitleTrack.uri(url, title: ..., language: ...))` **客户端即时叠加渲染与切换，无需重建服务端转码会话**。
  - **图形字幕（PGS / VobSub / DVBSub）**：在 `DeviceProfile` 中声明 `SubtitleMethod: Encode`，选中后通过重开带 `SubtitleStreamIndex` 的服务端 HLS 转码流由服务器烧录进画面。
  - **关闭字幕**：`player.setSubtitleTrack(SubtitleTrack.no())`；若当前处于服务端烧录字幕状态，则清除 `SubtitleStreamIndex` 并定点重连。

### 5.3 两期播放架构（策略模式隔离）
播放器 UI（`JellyfinPlayerScreen`）与会话上报逻辑保持统一，通过 `PlaybackStrategy` 隔离解码差异：

#### 第一期：服务端转码解码（HLS）
1. **请求流信息**：调用 `POST /Items/{itemId}/PlaybackInfo`，Body 传入：
   - `UserId`、`MediaSourceId`、`StartTimeTicks`、`AudioStreamIndex`、`SubtitleStreamIndex`
   - `MaxStreamingBitrate`（支持播放器内切换：原画限制/20M/8M/4M）
   - 保守的 `DeviceProfile`：`DirectPlayProfiles: []`（第一期强制走服务端统一封装与转码），`TranscodingProfiles` 指定 `Protocol: hls`、`Container: mp4`/`ts`、`VideoCodec: h264`、`AudioCodec: aac,mp3`，`SubtitleProfiles` 对文本字幕用 `External`、图形字幕用 `Encode`。
2. **拉流播放**：使用返回的 `TranscodingUrl` 配合 `httpHeaders: {'Authorization': ...}` 交给 `media_kit` 的 `Player.open(Media(url, httpHeaders: ...))`。
3. **会话与转码清理（必须严格闭环）**：
   - 起播：`POST /Sessions/Playing`
   - 每 10 秒心跳 + 暂停/Seek/切轨瞬间：`POST /Sessions/Playing/Progress`
   - 退出/切换条目/切换音轨与码率时：`POST /Sessions/Playing/Stopped` **并调用** `DELETE /Videos/ActiveEncodings?deviceId={deviceId}&playSessionId={playSessionId}` 立即终止服务端 FFmpeg 进程，防止服务端 CPU/磁盘泄漏。

#### 第二期（已实现）：本地硬件加速直连解码（Direct Play）
1. **开启直连 Profile**：在 `DeviceProfile` 中补全 `DirectPlayProfiles`（`mkv,mp4,webm,mov` + `h264,hevc,av1,vp9` + `aac,ac3,eac3,dts,truehd,flac`），优先拉取 `/Videos/{itemId}/stream?Static=true&MediaSourceId=...`。
2. **libmpv 硬件解码**：
   - 初始化 `VideoController` 时配置 `VideoControllerConfiguration(hwdec: 'auto-safe', enableHardwareAcceleration: true)`（Windows D3D11VA / macOS VideoToolbox / Linux VAAPI）并监听 `hwdec-current`。
   - 保持现有规则：绝不在 Windows runner 中使用 `DartProject::set_gpu_preference`（避免破坏 `media_kit` 纹理）。
3. **直连轨道切换与失败回退**：直连模式下所有内封音轨、文本/图形字幕均通过 `media_kit` 原生 `setAudioTrack` / `setSubtitleTrack` 毫秒级切换；若遇硬解失败或服务端拒绝直连，自动降级为第一期的服务端转码方案。
4. **设置开放**：在「设置 → Jellyfin」开放解码模式选择（本地硬件加速 Direct Play / 服务端 HLS 转码）。

---

## 六、分阶段实施计划

| 阶段 | 目标 | 核心交付物 | 镜像测试与验收标准 |
|---|---|---|---|
| **M1 · 连接与认证基座** | 建立客户端协议层、存储层与认证 UI | `jellyfin_models.dart`、`jellyfin_client.dart`、`jellyfin_auth_service.dart`、`jellyfin_connect_dialog.dart`、`settings_jellyfin_section.dart`、ARB 双语词条 | `test/services/jellyfin/`（Mock HTTP 测试 Header、Quick Connect 状态机、用户名密码登录、401 脱敏、持久化读写）；`flutter analyze --fatal-infos` 0 警告 |
| **M2 · 媒体库浏览界面** | 替换 `_LibraryPlaceholder`，落地类 Infuse 发现页与海报墙 | `jellyfin_library_service.dart`、`library_shell.dart`、`library_sidebar.dart`、`library_home_view.dart`、`library_grid_view.dart`、`library_cards.dart` | 首页四区块加载、分页海报墙筛选/排序、搜索联动、未连接引导态、深浅色与缩放测试（`test/widgets/library/`） |
| **M3 · 详情页与完整组织形态** | 电影/剧集/合集详情页，覆盖分段、多版本与花絮 | `media_detail_screen.dart`、AdditionalParts 加载、MediaSources 切换、季/集面板、技术规格徽标、已看/收藏同步 | 覆盖分 Part 电影、多季剧集（含 Season 0）、多版本切换的 Widget 与 Service 测试 |
| **M4 · 播放器（第一期服务端转码）** | 完整可用播放器，闭环会话与切轨 | `jellyfin_playback_controller.dart`、`jellyfin_player_screen.dart`（章节进度条、音轨/字幕/画质/分段/版本菜单、Next Up 浮层、桌面快捷键） | 验证 `PlaybackInfo` 构造、外挂字幕免重连、烧录字幕/切音轨释放旧 `ActiveEncodings`、10s 心跳与退出清理 |
| **M5 · 第二期本地硬件加速** | 支持 Direct Play + `libmpv` 硬解与自动回退 | 扩展 `DeviceProfile`、直连 `PlaybackStrategy`、`hwdec=auto-safe`、设置页开关 | Windows/macOS/Linux 真机硬解播放、内封图形字幕直出、失败自动回退 HLS 验证 |

每个里程碑完成时均需通过 CI 等效三项检查：
- `dart format --output=none --set-exit-if-changed .`
- `flutter analyze --fatal-infos`
- `flutter test`
