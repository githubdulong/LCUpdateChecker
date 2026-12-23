<div align="center">
  <img width="240" height="240" src="./assets/icon.png" alt="LCUpdateChecker">
</div>

<div align="center">
  <h1><b>LCUpdateChecker</b></h1>
  <p><i>LiveContainer 已安装 App 更新检测插件 · 插件内下载安装 · 桌面宠物提醒 · SideStore+LiveContainer 备份 · 支持中文 / 英文</i></p>
</div>

<div align="center">

[![Release](https://img.shields.io/github/v/release/githubdulong/LCUpdateChecker?style=for-the-badge&label=Release&color=2F7BFF)](https://github.com/githubdulong/LCUpdateChecker/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-iOS%2015%2B%20%7C%20LiveContainer-4F93FF?style=for-the-badge)](https://github.com/LiveContainer/LiveContainer)
[![License](https://img.shields.io/github/license/githubdulong/LCUpdateChecker?style=for-the-badge&label=License&color=22C55E)](./LICENSE)

</div>

<p align="center"><b>简体中文</b> · <a href="./README.en.md">English</a></p>

> **English Introduction**  
> LCUpdateChecker is a tweak for LiveContainer that detects updates for installed apps from AltSources, GitHub Releases, or local IPA/source files. It adds iOS-style icon badges, downloads IPAs inside the tweak and hands them to LiveContainer for installation, provides a draggable animated desktop pet with multi-finger triggers, supports a full Chinese / English UI, includes SideStore+LiveContainer backup (disabled by default), and can update itself from this repository's latest GitHub Release.

## 项目简介

LCUpdateChecker 是运行在 **LiveContainer** 中的更新检测插件（Tweak，未签名 `dylib`）。它读取 LiveContainer 已安装的 App，对比 AltStore 源、GitHub Release 或本地 IPA / 本地源 JSON 中的版本，在有更新时给出图标角标、系统通知和桌面宠物提醒，并支持在插件内直接下载 IPA 交给 LiveContainer 安装。

插件同时带本体自检：检查 `githubdulong/LCUpdateChecker` 的最新 Release，发现新版本时桌面宠物会红色闪烁，可在设置里「检查本体更新」→「下载并自动替换」，点击该插件签名并重启 LiveContainer 完成升级。

## 功能特性

### 更新检测

- 检测 LiveContainer 内已安装 App 的版本更新。
- **三种检测来源**：
  - **已安装的源地址**：读取 LiveContainer 已添加的 AltSource JSON，按 `bundleId` 精确匹配版本；
  - **全网 GitHub**：按 App 名称搜索 GitHub Release，经严格筛选后匹配仓库；
  - **本地 IPA 与本地源 JSON**：读取本地 IPA 文件或本地源 JSON 进行版本对比。
- **卡片式设置页**：浅灰背景、白色大圆角分组卡片，分组标题与简短说明在卡片上方；设置按常用、可更新、检测、GitHub、桌面宠物、通知、诊断与关于分组，同类项聚类相邻；开关右对齐，检测范围与红点样式为分段选择器。
- **加强检测**：
  - **bundleId 精确反查 GitHub**：优先用真实 `bundleId` 搜索仓库描述，再逐级补充名称查询，中文 App 名也能匹配；
  - **包内链接提取仓库**：从安装包的 `Info.plist` / `LCAppInfo.plist` 链接类字段提取 `owner/repo`，链接明确时高置信自动绑定；
  - **内置五大源聚合**：默认补入 SideStore Community、AltGallery、CyPwn、Quantum Source++、WuXu 五个大源，可在设置中关闭；
  - **置信度分级**：评分 ≥100 且领先第二名 ≥25 自动绑定并本轮检测，其余进入待确认，防止同名误绑。
- **GitHub 候选严格筛选**：同时满足名称匹配、iOS 信号与 Release 带可安装资产（IPA / TIPA 等）才进入候选，避免同名 App 误绑。
- **候选绑定管理**：支持逐个确认候选、全部绑定最佳候选、手动填写 `owner/repo` 或仓库链接绑定、解除单个绑定、清除全部绑定并重新匹配。绑定页分 GitHub 匹配、其他 App、待确定三区：源已匹配或主动选了自动的进其他 App 并标注源是否匹配；没选过自动的默认状态源未匹配才待确定；已忽略不在绑定页显示，统一进设置忽略列表。
- **GitHub Token 可选配置**：自行填写并保存在本机钥匙串，支持验证 Token 与查询剩余额度；未填写时使用匿名额度。
- **自动检测**：支持 1 / 3 / 6 / 12 / 24 小时或手动间隔，启动、回到前台与定时唤醒时检查；后台另有轻量检测（见下），受 iOS 调度限制不保证准时。
- **检测进度与结果汇总**：立即检测时显示当前进度；完成后汇总可更新数量、待确认数量、耗时与异常提示。
- **结果缓存与失效**：检测结果与候选缓存保存在本机；覆盖安装新版后自动校验本地已安装版本，立即清除已过期的更新提示与角标，详情页读取实时版本。

### 更新提示自动清除

- 覆盖安装到新版本后，启动、列表刷新与角标重绘会校验已安装版本；本地版本 ≥ 缓存的 `latestVersion` 时立即移除更新项并清除红点 / 角标。
- 更新详情与角标菜单读取实时本地版本，不再显示旧缓存版本。
- 修复新版本号胶囊在 `latestVersion` 自带 `v` 前缀时显示成 `vv1.3.4` 的问题。
- 覆盖安装后若仍有短暂残留，重启 LiveContainer 或点一次「立即检测」即可刷新。

### 角标与更新操作

- 在 LiveContainer 的 App 图标右上角显示 **iOS 风格红点角标**，或切换为 **新版本号胶囊**。
- 点按角标弹出菜单：**更新** / **查看更新详情** / **忽略此版本**。
- **插件内下载并安装**：点「更新」后在插件内下载 IPA，下载完成自动交给 LiveContainer，由 LC 弹出「安装新的 / 覆盖」选择；不跳转网页。
- **内嵌更新说明**：更新详情内直接查看 Release notes 或源提供的更新说明。
- **忽略列表**：唯一忽略汇总，收录绑定页忽略的 App、长按忽略与忽略此版本，分别标注 App 忽略/版本忽略，可分别取消或一键全部恢复。

### 触发方式与桌面宠物

- **默认桌面宠物**：桌面宠物是默认触发方式，点宠物打开设置。拖到屏幕中间可以停在原处，靠近左右边缘才会按延迟设置靠边收起；靠边后按探头间隔探头，点按或拖出恢复完整显示。
- **宠物跟随当前页面**：打开哪个 App 宠物就来到哪个，旧页面立即消失，始终只显示一只；回 LiveContainer 主页自动恢复。
- **宠物形象**：默认是程序绘制的哆啦A梦动态形象，也可使用自定义图片，或下载在线动画形象。详见[桌面宠物参数](#8-桌面宠物参数)。
- **下载主题五来源**：「下载主题」里有 Codex Pets、鲸鱼娘、哈希仙人、Clawd 官方、Muse 五个来源，点进每个来源全部列出，选哪个下载哪个，不整包下载；点「下载」徽标直接下载，点卡片先预览。下载后按原生动画播放，不限缓存个数。
- **已下载分类管理**：已下载的形象在「宠物形象」页按 Codex Pets / 鲸鱼娘 / 哈希仙人 / Clawd 主题 / Muse动画 / 自定义分类，以卡片分组展开或收拢；点选即启用，左滑或长按可删除单个形象，「清理已下载」二次确认后清干净。
- **状态闪烁**：有 App 更新时桌面宠物黄色闪烁；本地 IPA / 本地源更新或本体更新时红色闪烁。
- **其他触发方式**：多指点按（2 / 3 / 4 / 5 指）、多指长按、摇一摇，可在设置「打开方式」中切换；设置页只显示当前触发方式相关的设置，不相关的不出现。

### 通知与维护

- 系统更新通知与测试通知（通知挂在 LiveContainer 名下）。
- **中英双语**：设置页右上角对勾下方小窗左点中文、右点 English，全界面即时切换；显示模式跟随系统。
- 自动检测间隔、检测范围、本地检测开关。
- 后台零启动：快捷指令/AppIntent 后台拉起 LiveContainer 或 LiveProcess 刷新 SideStore 证书时，插件不装宠物、不起定时器、不扫界面、不替换通知代理、不做文件迁移；只在宿主真正进入前台 Active 后初始化，避免抢后台执行预算干扰证书刷新。
- 后台轻量检测（尽力而为）：证书刷新永远优先——刷新进行中不检测、已开始的后台检测立即中止；刷新结束后若到了检测间隔，顺带轻量检测一次，另有系统后台任务机会式检测。只查源与已绑定 GitHub 仓库（按检测范围），不做全网搜索、本地 IPA 与本体自检；跑不完或失败整轮丢弃、不动旧红点。定时检测按最新一次完成检测（手动/自动/后台/App 内延迟）的时间计算下一次。打开 App 后 30 秒若已到间隔，会在 App 内异步补检一次，不卡启动。iOS 不保证后台准时运行，手动杀掉 LiveContainer 后系统通常不再后台拉起。
- 源管理：添加额外源、停用 / 启用源。
- 诊断信息页：记录每次检测步骤、候选筛选、异常与限流原因。
- **本体自检**：检查本仓库最新 GitHub Release，与当前版本比较；有更新时红色闪烁，设置页「检查本体更新」可查看说明并下载自动替换新 `dylib`。

### SideStore+LiveContainer 备份（默认未启用）

- **全量备份 / 恢复 / 校验**：支持把 LiveContainer 与 SideStore 的全部数据（已安装 App 与数据、插件、设置、缓存、钥匙串与 SideStore 账户）备份为单个 ZIP 压缩包，恢复时直接选压缩包流式解压，校验时直接读包内目录与校验和、不解压落地；删除 LiveContainer 重装后也可凭备份恢复。
- **备份位置自选**：可保存到本机「文件」、iCloud 或外置存储；已有备份时可覆盖、保留两者或取消，与 iOS「文件」App 逻辑一致；校验只针对所选位置里最新的那个备份包。
- **排除项**：缓存、tmp、SideStore 本体三个开关默认开启（不全量备份），也可按指定 App 排除；SideStore 只排除本体防旧签名，账户与数据保留。钥匙串、SideStore 账户与设置永不排除，被排除的内容恢复时不会被删除，旧备份里的 SideStore 本体恢复时也会跳过。
- **SideStore 侧载信息单独备份**（二合一版）：备份页「自定义」里开启「保留项」后，只备份勾选的 SideStore 账户、签名证书与 Anisette 服务器，生成独立的 `SideStoreInfoBackup-*.json` 文件（与全量备份包不同名、不冲突）；按钮自动变为「侧载备份 / 侧载恢复」，已有侧载包时同样可覆盖、保留两者或取消。校验不分模式，本体包与侧载包都能选、自动识别；恢复按模式选对应包。单版 LiveContainer 无 SideStore，不显示保留项。
- **WebDAV**：可配置 WebDAV 服务器，备份包流式上传、远程列包恢复、只校验远程最新包；密码存钥匙串，不落明文。SMB 可经 iOS「文件」App 连接服务器后选为备份位置。
- **后台续备**：备份可切后台继续，进程被挂起或杀掉后重开会自动续备，完成或失败发通知，不用一直停在页面等。
- **单文件失败不作废整份**：单个文件多法重试仍读不了时跳过继续备份，跳过清单写入备份并在完成时明示；含跳过清单的备份仍可校验与恢复。
- 该功能**默认未启用**。

## 依赖与致谢

<p align="center">
  <a href="https://github.com/LiveContainer/LiveContainer">
    <img src="https://avatars.githubusercontent.com/u/206676373?v=4" width="96" height="96" alt="LiveContainer">
  </a>
  <br>
  <sub>本插件以 Tweak 形式注入 LiveContainer 使用</sub>
</p>

| 项目 | 说明 |
| --- | --- |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) | **必需依赖**。LCUpdateChecker 以 Tweak（`dylib`）形式注入 LiveContainer，依赖其 Tweak 加载机制、安装弹窗与 App 列表；离开 LiveContainer 无法独立运行。 |
| [Getipa](https://github.com/sngxpro3/Getipa) | **可选参考与致谢**。感谢 Getipa 项目在 IPA 来源与更新管理思路上的参考与启发，非运行时依赖。 |

## 安装

1. 安装插件前，在 LiveContainer 设置页连续点击版本号 5 次，开启开发者设置（Developer Settings），然后打开「向 LiveContainer 加载模块」开关。插件依赖该开关加载，不开启不生效。
2. 打开 [Releases](https://github.com/githubdulong/LCUpdateChecker/releases/latest)，下载最新 Release 里的 `LCUpdateChecker.dylib`（单个未签名 dylib，Release 只附这一个文件）。
3. 将 `LCUpdateChecker.dylib` 放入 LiveContainer 的 **Tweaks** 文件夹（可在「文件」App 的 LiveContainer 目录中找到）。
4. 回到 LiveContainer，在 Tweaks 列表中**点击该插件进行签名**。  
   **重要：必须签名后插件才会被加载，未签名不生效。**
5. 完全退出并重新启动 LiveContainer。
6. 启动后默认会出现桌面宠物，点桌面宠物打开 LCUpdateChecker 设置。若想改用多指点按、多指长按或摇一摇，可在设置页「打开方式」中切换。

> 如果 LiveContainer 的 Tweaks 列表支持开关，请同时确认 `LCUpdateChecker` 已启用。

## 升级与卸载

### 升级

- **手动升级**：下载新版 `LCUpdateChecker.dylib`，覆盖 Tweaks 文件夹中的旧文件，回到 LiveContainer 重新点击该插件签名，然后重启 LiveContainer。
- **插件内升级**：打开 LCUpdateChecker 设置 →「检查本体更新」→「下载并自动替换」。插件会覆盖 Tweaks 文件夹中的旧 `dylib`，随后在 LiveContainer 里点击该插件签名，再重启 LiveContainer 生效。

### 卸载

删除 LiveContainer 的 Tweaks 文件夹中的 `LCUpdateChecker.dylib`，然后重启 LiveContainer 即可。

## 使用说明

### 1. 打开设置

默认触发方式为**桌面宠物**，点宠物打开设置。也可以在设置「打开方式」里把触发方式改为：

- 桌面宠物（默认）：点宠物打开设置，并可调节宠物形象与滑杆参数
- 多指点按（默认 3 指，可改 2 / 4 / 5 指）
- 多指长按（指数跟随多指点按的指数设置）
- 摇一摇

设置按分组排列（打开方式、可更新、检测、GitHub、桌面宠物、通知、诊断与关于等），同类设置归类在一起；切换触发方式后，设置页只显示当前触发方式相关的设置，例如选多指点按才显示触发指数，选桌面宠物才显示宠物相关设置。

### 2. 选择检测范围

| 检测范围 | 行为 |
| --- | --- |
| 已安装的源地址 | 读取 LiveContainer 已添加的 AltSource，按 `bundleId` 精确匹配版本 |
| 全网 GitHub | 通过 GitHub 搜索仓库，结合名称、iOS 信号与 Release 资产筛选候选 |
| 源 + GitHub 双开 | 同时使用以上两种方式，源与 GitHub 版本可交叉验证 |

另外，「本地检测（IPA / 本地源）」开关可启用本地 IPA 与本地源 JSON 检测，与上面的检测范围独立生效。

「内置大源聚合」默认开启，会自动补入 SideStore Community、AltGallery、CyPwn、Quantum Source++、WuXu 五个源，按 `bundleId` 精确匹配零误绑；不需要时可在设置最底部「内置大源聚合」关闭。

### 3. 申请并填写 GitHub Token

未填写 Token 时使用匿名额度（约 60 次/小时）。建议填写自己的 Token，免费额度为 **5000 次/小时**（GitHub Search API 另有独立的每分钟限额）。

1. 登录 GitHub，点击右上角头像 → **Settings**。
2. 左侧最下方进入 **Developer settings** → **Personal access tokens**。
3. 选择 **Tokens (classic)** 或 **Fine-grained tokens**，点击生成新 Token。只查询公开仓库时无需勾选额外权限；生成后复制 Token。
4. 打开 LCUpdateChecker 设置 →「GitHub Token」，粘贴并保存。
5. 点「验证 Token / 额度」确认 Token 可用并查看剩余额度。

Token 只保存在本机钥匙串（Keychain）中，仅用于向 GitHub API 发起请求。

### 4. 检测与查看结果

- 点「立即检测」执行一次完整检测，设置页顶部行会显示实时进度（扫描 App、查询源、搜索 GitHub 等）。
- 检测完成后显示结果汇总：可更新数量、待确认候选数量、耗时、异常或限流提示。
- LiveContainer 的 App 图标右上角出现角标；设置页「可更新」分区也会列出当前可更新的 App 与版本。
- 点按角标弹出菜单：
  - **更新**：在插件内下载 IPA 并交给 LiveContainer 安装；
  - **查看更新详情**：查看当前版本 → 新版本、来源与内嵌更新说明；
  - **忽略此版本**：不再提示该 App 的当前版本。

### 5. GitHub 候选与绑定

GitHub 搜索可能遇到同名 App。插件会优先用 `bundleId` 精确反查仓库，并从包内 `Info.plist` / `LCAppInfo.plist` 提取仓库链接；候选按置信度分级：高置信自动绑定并本轮检测，低置信留在待确认。候选列表只保留通过「名称匹配 + iOS 信号 + Release 带可安装资产」严格过滤的仓库：

- 进入设置 →「GitHub 绑定」，逐条查看候选仓库（显示仓库名、星标、最新版本与描述），点选正确仓库即完成绑定并重新检测。
- **全部绑定最佳候选**：对所有待确认候选，只绑定通过严格过滤的最佳候选。
- **手动绑定**：选择 App 后填写 `owner/repo` 或 GitHub 仓库链接。
- **清除全部绑定并重新匹配**：解除所有绑定（含手动绑定）并清空候选缓存，然后重新检测。
- 已绑定列表中点按可解除单个绑定或打开对应 GitHub 仓库。
- 若本地版本与候选仓库最新版本跨度异常，界面会显示 ⚠️ 提示，请核对来源后再绑定。

### 6. 插件内更新与 LC 安装

点击角标菜单的「更新」或详情页右上角「更新」后：

1. 插件在应用内下载 IPA，显示下载进度；失败会自动重试。
2. 下载完成自动交给 LiveContainer，LC 会弹出「安装新的 / 覆盖已有」提示。
3. 安装由 LiveContainer 完成，全程不跳转浏览器。

如果 Release 资产不是 IPA（例如 zip / deb / 插件包），插件会提示无法直接安装，需要手动处理。

### 7. 本体自检更新

LCUpdateChecker 会检查 `githubdulong/LCUpdateChecker` 的 GitHub Release 最新版本：

- 检测到本体有新版本时，桌面宠物红色闪烁。
- 设置页 →「检查本体更新」显示当前版本 → 最新版本，可查看更新说明、执行「下载并自动替换」或重新检查。
- 下载后会自动覆盖 Tweaks 文件夹中的 `LCUpdateChecker.dylib`，在 LiveContainer 里点击该插件签名并重启 LiveContainer 后生效。

### 8. 桌面宠物参数

将「打开方式」设为「桌面宠物」（默认），打开「宠物形象」选择形象。默认形象是程序绘制的哆啦A梦（全身动态、透明底，带挥手、眨眼、呼吸浮动等动作，拖拽时倾斜、靠边时探头）；也可以点「自定义图片」填写 PNG / JPG 图片直链使用自己的图片，或从「下载主题」下载在线动画。

#### 下载主题（五个来源，选哪个下载哪个）

进入「宠物形象」→「下载主题」，顶部切换五个来源：

| 来源 | 内容 |
| --- | --- |
| Codex Pets | [codex-pets.net](https://codex-pets.net) 社区宠物，可在顶部搜索，列表显示预览图、名称和作者 |
| 鲸鱼娘动画 | [whale.clawdondesk.com](https://whale.clawdondesk.com) 的鲸鱼娘动画，全部列出 |
| 哈希仙人 | [hash-sage-art.pages.dev/progress](https://hash-sage-art.pages.dev/progress) 的哈希仙人动画，全部列出 |
| Clawd 官方 | Clawd 官方主题目录，全部列出 |
| Muse | 作者 Mutu（githubdulong）由 MuTu 利用 Muse app 制作的 48 个 APNG 桌面宠物动画，目录来自 [githubdulong/mutu-pet-themes](https://github.com/githubdulong/mutu-pet-themes)，全部列出，选哪个下载哪个 |

- 点进来源后全部条目都列出来，**选哪个下载哪个**，只下载你点选的那一个，不会整包下载。
- **点「下载」徽标直接下载**，下载时显示进度；**点卡片本身先预览**，看清形象和动画后再决定下不下载。
- 下载完成后按**原生动画**播放（Codex Pets 按其 spritesheet 原生帧动画切帧播放，鲸鱼娘 / 哈希仙人 / Muse 按原始动画逐帧播放，Muse 预览页也动），不是静态图，也不会交叉淡化重影。
- **不限缓存个数**：每个来源下载多少个都可以，不会自动覆盖或删除先前下载的形象；不需要的在「已下载」里手动删除即可。
- 下载失败时会有明确报错，重新点选即可重试；下载中的条目不要重复点。

本地主题支持 PNG、APNG、WebP 和 SVG。SVG 播放器支持常用 CSS 关键帧，不执行脚本。缺少贴边待机素材时复用普通待机，显式关闭贴边的主题只在展开模式下显示。

#### 已下载形象的管理

下载好的形象统一出现在「宠物形象」页的「已下载」区域：

- 按 **Codex Pets / 鲸鱼娘 / 哈希仙人 / Clawd 主题 / Muse动画 / 自定义** 分类分组，以卡片形式排列，分类可展开或收拢，默认收拢、点开才展开，页面不拥挤。
- **点选某个形象即启用**为当前宠物，当前生效的形象会显示真实预览；切换后立即生效，不用重启。
- **左滑或长按**某个已下载形象并确认即可删除。删除本地主题会移除对应的整个文件夹；删除当前正在使用的形象后会回到默认哆啦A梦。
- 「**清理已下载**」会先二次确认，确认后把已下载形象清干净；取消则不删任何东西。
- 已下载形象的显示以实际文件为准：下载完成后回到「宠物形象」页即可看到并点选，不需要手动搬文件。

#### 存储位置

- 插件的全部文件统一收纳在 LiveContainer 的 `Documents/LCUpdateChecker/` 下，按用途分类存放（下载的动画、缓存、日志等都在里面），不再散落在 Documents 各处；旧版本散落的文件会自动迁移进来。
- 「存储」区可以**指定下载文件夹**：选好后界面会显示当前路径，之后的下载和使用都走这个文件夹。
- 点「**恢复默认存储**」回到默认位置 `Documents/LCUpdateChecker/`，界面同步显示恢复后的路径。
- 指定位置只在「存储」区设置一处，每个已下载条目旁不再单独显示路径。

#### 滑杆参数（改完即时生效）

| 参数 | 范围 | 默认值 | 说明 |
| --- | --- | --- | --- |
| 桌面宠物大小 | 24–120 | 85 | 滑杆调节，松手即按新大小显示 |
| 靠边透明度 | 10%–90% | 20% | 靠边虚化后的不透明度，数值越小越淡 |
| 靠边隐藏延迟 | 0–60 秒 | 10 秒 | 靠边后多久虚化收起；滑杆最左为不隐藏 |
| 探头间隔 | 1–30 秒 | 每 5 秒 | 靠边后每隔多久探头一次；滑杆最左为不探头 |

- 拖拽时桌面宠物会随速度倾斜，松手后弹簧吸边；停在屏幕中间时不会被强制吸到边缘。
- 靠边后按「靠边隐藏延迟」虚化，只留一小部分在屏幕内，按「探头间隔」探头滑出；点按或拖出恢复完整显示。
- 宠物在 LiveContainer 主页和其他 App 里都显示，并且始终只显示一只；打开设置页时宠物会先隐藏，避免和设置页重叠。
- 有 App 更新时黄色闪烁，本地 IPA / 本地源更新或本体更新时红色闪烁，不再用数字角标压在宠物上。

### 9. 通知与诊断

- 打开「更新通知」时会申请系统通知权限。如果未授权，可在 iOS 设置 → LiveContainer → 通知中开启。插件前台运行时系统不显示横幅，通知会进入通知中心。
- 「测试通知」会安排一条 3 秒后的测试通知，用于确认通知通道是否正常。
- 「诊断信息」展示最近一次检测的详细步骤、候选筛选、错误与限流原因；遇到问题时先看这里。

## 设置项一览

| 设置项 | 说明 |
| --- | --- |
| 语言（中 / EN） | 设置右上角蓝色对勾下面的胶囊分段，左中文右英文即时切换；显示模式恒跟随系统 |
| 启用更新检测 | 总开关 |
| 打开方式 | 桌面宠物（默认）/ 多指点按 / 多指长按 / 摇一摇；只显示当前触发方式相关的设置 |
| 触发指数 | 2 / 3（默认）/ 4 / 5 指（多指点按 / 长按时显示，长按跟随此指数） |
| 检测间隔 | 1 / 3 / 6 / 12 / 24 小时或手动 |
| 检测范围 | 已安装的源地址 / 全网 GitHub / 源 + GitHub 双开 |
| 本地检测（IPA/本地源） | 启用本地 IPA 与本地源 JSON 检测 |
| GitHub Token | 填写个人 Token，保存在本机钥匙串 |
| 验证 Token / 额度 | 验证 Token 并查询剩余 API 额度 |
| 源管理 | 管理额外源与停用源 |
| GitHub 绑定 | 确认候选、全部绑定、手动绑定、清除错绑 |
| 忽略列表 | 查看全部已忽略（App 忽略/版本忽略）并恢复 |
| 红点样式 | 红点 / 新版本号胶囊 |
| 更新通知 | 检测到更新时发送系统通知 |
| 测试通知 | 安排一条测试通知 |
| 诊断信息 | 查看最近一次检测日志 |
| 恢复默认设置 | 诊断下面单独红卡，二次确认；全部设置回默认、宠物回哆啦A梦，不删已下载动画/下载文件夹/Token/绑定/源/忽略列表 |
| 立即检测 | 立即执行一次完整检测 |
| 宠物形象 | 默认哆啦A梦、自定义图片，以及已下载的 Codex Pets / 鲸鱼娘 / 哈希仙人 / Clawd 主题 / Muse动画 / 自定义分类（卡片展开收拢、点选启用、左滑或长按删除） |
| 宠物形象 → 下载主题 | Codex Pets / 鲸鱼娘 / 哈希仙人 / Clawd 官方 / Muse 五来源全部列出，选哪个下载哪个；点下载徽标直下、点卡片预览，原生动画，不限缓存个数 |
| 宠物形象 → 存储 | 指定下载文件夹（显示当前路径）、恢复默认存储 `Documents/LCUpdateChecker/`、清理已下载（二次确认） |
| 桌面宠物大小 | 24–120 滑杆，默认 85 |
| 靠边透明度 | 10%–90% 滑杆，默认 20% |
| 靠边隐藏延迟 | 0–60 秒滑杆，默认 10 秒，最左不隐藏 |
| 探头间隔 | 1–30 秒滑杆，默认每 5 秒，最左不探头 |
| 检查本体更新 | 检查并下载插件自身新版本 |
| 内置大源聚合 | 默认开启，聚合 SideStore Community / AltGallery / CyPwn / Quantum Source++ / WuXu 五个源，可关闭 |

## 常见问题（FAQ）

### 启动闪退 / 提示安全模式怎么办？

插件带有启动保护：如果上一次初始化没有完成（闪退、被强杀或异常退出），再次打开 LiveContainer 时会自动进入**安全模式**，跳过 hook 与自动检测，只保留基础手势，避免反复崩溃。处理方式：

1. 完全退出 LiveContainer，再重新打开一次，通常会恢复正常模式。
2. 若仍异常，检查设置页「诊断信息」或 LiveContainer Documents 下的 `LCUC.log`，确认是哪个 hook / 步骤出错。
3. 仍无法恢复时，先删除 Tweaks 中的 `LCUpdateChecker.dylib` 重启 LC 确认系统正常，再重新放入并签名。

### 提示 GitHub 搜索限额 / 检测很慢怎么办？

GitHub 的仓库搜索接口有**单独的限额**（约 30 次/分钟），与普通 API 额度分开计算。匿名访问还会受 60 次/小时的总限额限制。插件遇到限流会使用缓存并继续已有结果，诊断信息中会标注「搜索限额 / 已节流缓存」。

- 填写自己的 GitHub Token 可将普通 API 额度提高到 5000 次/小时；
- 降低检测频率，避免短时间内反复点「立即检测」；
- 优先使用「已安装的源地址」模式，必要时再开启全网 GitHub；
- 等待一段时间后重试。

### 同名 App 绑定错了怎么办？

进入设置 →「GitHub 绑定」：

1. 在「已绑定」列表点按错误项，选择「解除绑定」；
2. 或直接使用「清除全部绑定并重新匹配」（会清空全部绑定和候选缓存并重新检测）；
3. 重新检测后，在「待确认」中逐个核对仓库名、星标与描述，点选正确仓库；
4. 候选都不对时使用「手动绑定」，填写正确的 `owner/repo`；
5. 如果候选仓库最新版本与本地版本跨度异常，界面会出现 ⚠️ 提示，请先打开仓库确认再绑定。

### 下载失败如何排查？

- 插件会自动重试 2 次；仍失败时先确认该 Release 是否提供 `.ipa` / `.tipa` 资产；
- 检查网络与代理是否能访问 `github.com` 与 `objects.githubusercontent.com`；
- 确认设备剩余存储空间充足；
- 若提示「下载内容不是有效的 IPA」，通常是源地址失效或返回了网页 / 错误页，重新检测或改用手动绑定；
- 安装阶段由 LiveContainer 处理，若 LC 未弹安装提示，检查 LiveContainer 是否正常运行以及是否支持 `livecontainer://install`。

### 覆盖安装新版后还显示更新 / 红点怎么办？

安装新版后，插件会校验已安装版本并立即清除过期更新提示与角标。若界面仍有短暂残留，重启 LiveContainer 或点一次「立即检测」即可；仍不消失则查看「诊断信息」确认读到的本地版本。

### 红点 / 角标不显示怎么办？

1. 先确认设置页「可更新」列表里确实有更新；有更新才显示角标。
2. 检查「红点样式」是否选成了新版本号胶囊，以及该 App 是否在「忽略列表」中。
3. 打开「诊断信息」查看是否出现 `banner class=NOT FOUND` 或 badge hook 失败：角标依赖 LiveContainer 的 `LCAppBannerRootView` 布局 hook，LiveContainer 大版本升级后类名或层级可能变化。
4. 角标异常时仍可通过设置页的「可更新」列表进入更新；请把诊断信息反馈到 Issues 以便适配新版 LiveContainer。

### 桌面宠物不显示 / 出现两只怎么办？

1. 先确认「打开方式」选的是「桌面宠物」；选了多指或摇一摇时宠物不显示是正常的。
2. 宠物在 LiveContainer 主页和其他 App 里都显示且只显示一只；若短暂看到残影，完全退出并重启 LiveContainer 后再看。
3. 打开设置页时宠物会先隐藏，关掉设置页后恢复，这不是故障。
4. 仍不显示时看「诊断信息」，并确认插件已签名启用、「向 LiveContainer 加载模块」开关已打开。

### 下载的动画形象在哪里启用 / 删除？

下载完成后回到「宠物形象」页，在「已下载」里按 Codex Pets / 鲸鱼娘 / 哈希仙人 / Clawd 主题 / Muse动画 / 自定义分类展开，点选即启用；左滑或长按删除单个形象，「清理已下载」二次确认后全部清干净。下载位置可在「存储」区指定，恢复默认存储为 `Documents/LCUpdateChecker/`。

## 构建

仓库提供 GitHub Actions 工作流：push 到 `main` 自动构建未签名 `LCUpdateChecker.dylib` 并上传 artifact；推送 `v*` 标签自动创建 Release 并附上 dylib。

本地构建（需要 iOS SDK）：

```bash
./build.sh
# 可用 IOS_SDK 指定 SDK 路径
IOS_SDK=/path/to/iPhoneOS.sdk ./build.sh
```

依赖框架：`UIKit`、`Foundation`、`Security`、`QuartzCore`、`CoreGraphics`、`UserNotifications`、`BackgroundTasks`、`ImageIO`、`AVFoundation`、`CoreMedia` 与 `compression`。

## 注意事项

- 交付物为**未签名** `dylib`，安装到 LiveContainer 后必须点击插件完成签名，否则不会加载。
- 后台检测受 iOS 调度限制，只能尽力而为、不保证准时；启动、回前台、定时唤醒与手动触发的全量检测不受影响。
- 角标依赖 LiveContainer 的 `LCAppBannerRootView` 布局 hook 与 KVC 读取 `bundleId`；LiveContainer 大版本更新可能影响角标定位，设置页更新列表始终可用。
- 通知跟随 LiveContainer 的通知权限；插件在前台时系统不显示横幅，可在后台或通知中心查看。
- 本体自检下载的新 dylib 会自动替换 Tweaks 中的旧文件，点击该插件签名并重启 LiveContainer 后生效。
- 请仅将本插件用于你信任的源与 GitHub 仓库；全网 GitHub 搜索可能返回同名或非目标仓库，绑定前请核对。
- 插件文件统一收纳在 `Documents/LCUpdateChecker/` 并按用途分类；指定下载文件夹后下载与使用都走该文件夹，恢复默认存储即回到该目录。
- 在线动画形象为按需下载、本地缓存播放，下载多少个不限；使用前请留意各来源的许可说明。

## 致谢

- **鲸鱼娘动画**：素材来自 [whale.clawdondesk.com](https://whale.clawdondesk.com)，作者 ZipZipPipe、上善无形、鹿鹿，按 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hans) 许可（仅限非商业使用，相同方式共享）。本插件按需下载并本地缓存播放，未打包素材，与 DeepSeek 无关联且未获其背书。
- **哈希仙人**：动画来自 [hash-sage-art.pages.dev/progress](https://hash-sage-art.pages.dev/progress)，作者鹿鹿。本插件按需下载并本地缓存播放，未打包素材。
- **Codex Pets**：宠物来自 [codex-pets.net](https://codex-pets.net) 社区作者，点选后在线下载并按原生动画播放；各宠物版权归其作者所有。
- **Clawd 官方**：主题来自 Clawd 官方主题目录（clawd-themes），版权归各主题作者所有，许可见各主题附带 LICENSE；本插件按需下载并本地缓存播放，未打包素材，非商业转载或改编须署名原作者并相同方式共享，商业使用须另行授权。如认为侵权，请通过仓库 Issues 联系，将及时下架。
- **Muse**：48 个桌面宠物动画作者 Mutu（githubdulong），由 MuTu 利用 Muse app 制作，目录与素材来自 [githubdulong/mutu-pet-themes](https://github.com/githubdulong/mutu-pet-themes)。本插件按需下载并本地缓存播放，未打包素材。
- **哆啦A梦**：为程序绘制的非商业同人致敬形象，角色 © 藤子·F·不二雄 / 藤子制作 / 小学馆，未打包官方素材。
- [LiveContainer](https://github.com/LiveContainer/LiveContainer)：提供 Tweak 加载、模块加载开关与 App 安装能力，本插件的必需依赖。
- [Getipa](https://github.com/sngxpro3/Getipa)：IPA 来源与更新管理思路的参考项目，非运行时依赖。
- 所有为 LiveContainer 生态做出贡献的开发者。

## License

[MIT](LICENSE)
