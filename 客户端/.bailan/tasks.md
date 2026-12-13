# 任务清单

## 已完成(代码已写,未部署/未跑测试)
- 后端 card-auth-system:`/api/user/oauth/authorize`、`/api/user/oauth/token`(PKCE、loopback、一次性、5 分钟)
- 网站前端:`/account` 页(登录/注册/授权)
- relay-account:`startSignIn`/`cancelSignIn`、`allowHttp`
- relay-controller:暴露 `startSignIn`/`cancelSignIn`
- 设置页:账号密码表单 → 浏览器登录按钮
- 桌面欢迎页:登录(浏览器)→ 卡密激活页;删 API Key/稍后配置/官方 OAuth
- 启动判定 `needsWelcome({relayReady})`:中继已登录且卡密有效才跳过欢迎页
- `cordis.patch.yml`:relay-account 配 `apiOrigin: http://devin.tkaw.cloud` + `allowHttp: true`

## 待办
- 用户自己部署:重启 8002、重新构建网站前端 dist
- `pnpm build:artifacts` 重新生成各包 `.d.ts`(Node ≥ 22.19)
- relay-account `tests/account.spec.ts` 补 PKCE/startSignIn 用例;relay-controller `controller.spec.ts` 补 startSignIn
- 桌面端 `tests/welcome-*.spec.ts`、`welcome-renderer.client.spec.tsx`、`welcome-flow.e2e.ts` 仍按旧 API Key/官方 OAuth 写,需改
- llm-relay 的 `/api/v1/models`、`/chat/completions` 在 card-auth-system 中未找到,由 server-go(relay_server.exe)提供,线上 8002 需换成它或让 nginx 分流
- `apps/desktop/src/account-backend.ts` 现在无引用,确认后可删

## 2026-10-21 追加
- 客户端模型目录残留：`channel_sync.sync_client_models` 的 `gone` 改为「不在任何渠道里的非 `swe-*` 模型」，保存渠道即清理；`Models.vue` 说明同步更新
- 中继目录刷新：后台已返回 14 个，`/api/v1/models` 也已是 14 个（重启/等待目录刷新后生效）
- 首屏品牌：`ui-conversation` 的 `hero.headline` 中英均改为 `DevinHub`；`EmptyHero` 标题加 `data-testid="hero-headline"`；同步更新 `apps/web/tests/*.e2e.ts`、`snapshots/web/**`、`skeleton.client.spec.tsx`
- 未处理：首屏鲸鱼 `HeroFish` 仍是 DeepSeek 的官方标志，待用户提供自有 logo 再换
- 重新登录免输卡密：后端新增 `POST /api/license/restore`（`routers/license.py`、`schemas.py`），客户端 `RelayLicense.restore()` 在 `relay-account/changed` 后自动调用；2 个测试已过。旧后端无此接口时客户端静默跳过。**需用户部署后端并重启 8002**
- 系统提示词身份：`packages/bundle/web-app/cordis.patch.yml` 关闭固定的 "powered by DeepSeek Harness"，改为 "powered by DevinHub"；`snapshots/web/**/system-prompt.expected.md`(11 个)与 `replay-round-trip.e2e.ts` 已同步；`snapshots/session/` 约 80 个快照用其他 profile，未动
- 模型思考强度/上下文：`/v1/models` 输出 `reasoning_efforts`/`context_options`，`llm-relay` 读取并映射到 pi-ai 模型字段
- 模型免费/倍率：Go `internal/relay/openai.go` 从 `Catalog.Ratio()` 输出 `free`/`ratio`；`llm-relay` 的 `displayNameOf` 加“免费/高级 ×倍率”徽标；Go 测试与 `relay.spec.ts`(4/4) 已过。下拉框实际显示未目测
- 删除会话（永久删除）：JSONL `delete` → `WorkspaceRegistry.deleteSession` → `workspace-controller`（`@Remote('deleteSession')`、`workspace/session-loaded`、`WorkspaceDeleteSessionError`）→ `IWorkspaces.deleteSession` → `UiWorkspace.deleteSession` → 侧栏菜单“删除会话”(order 500)+确认框 `workspace.session-delete`。已加载会话拒绝并提示重启应用
  - 已跑：JSONL 删除用例、注册表 3 个删除用例、`workspace`/`workspace-controller` 两端/`ui-workspace` 类型检查；已执行 `scripts/generate-typert.ts`
  - 已同步：`client-runtime` 的 fake `IWorkspaces`、`workspaces-service`/`apply` 两个测试桩、两个包 README(中英)
  - 未写：删除菜单项/确认框的组件测试、控制器 Host 测试、`transport.client.spec.ts`/`runtime.client.spec.tsx` 的删除用例；未跑 ui-workspace 现有测试
  - **卡点**：`pnpm run gen-cordis-api` 报 14 处类型链接违规（`WorkspaceDeleteSessionRequest/Value`、`SessionPersistenceDeleteOptions`，以及 `RelayAccountView`、`RelayImageInput`、`RelayBackground`、`RelayLicenseView`、`RelayLicenseOutcome`、`LicenseCredentials`）。需登记到 `linkedTypePages`/`typeLinkExemptions` 后重新生成，再同步 `tool-cordis/src/api-catalog.ts`、`cordis-client-runner/src/client/api-catalog.ts` 与其 spec 的期望签名
  - 其他 `SessionPersistence` 实现（内存等）只搜了子类文件，默认基类实现为抛“不支持删除”，未逐个确认
- 补了 `relay-account`(`getState`/`getOrigin`/`readBackground`)与 `relay-license`(`getState`) 缺失的 JSDoc 描述（cordis 目录生成要求）
- 后台登录入口隐藏：前端路由 `/login` 改为 `/hq-7k3x9q`；未登录访问后台页面、接口 401 都跳用户页 `/account`；未知路径兜底重定向 `/account`；改密后跳新路径。后端 `/api/auth/login` 未动、未加限流/IP 限制（用户选择只改路径）。需重新 build `frontend/dist` 部署。vue-tsc 通过

## 2026-10-22 追加
- 正式包模型列表为空:根因是 `llm-relay` 从 `@deepseek-ai/dsh-llm-pi-ai/src/config.ts` 导入 `resolveProfiles`,而发布包只带 `lib/`,插件 import 失败(ERR_MODULE_NOT_FOUND)。已改为 `llm-pi-ai` 的 `index.ts` 导出 `resolveProfiles`,`llm-relay` 走公开入口。已跑 `build:lib:host` 通过;需用户重新打包验证。

## 模型图片识别开关
- 后台 client_model.supports_image -> /api/license/models 下发 -> server-go catalog.options.image -> /v1/models 的 input_modalities -> llm-relay 映射为 pi-ai input。
- 后台批量接口 POST /api/models/batch-image {ids, supports_image}，Models.vue 勾选后批量开启/关闭。
- 未开启的模型 input_modalities 仅 text，客户端会提示不支持图片。

## 图片输入修复（llm-relay 附件服务）
- 现象：图片通过能力校验后仍报 `pi-ai image input requires the durable attachment service` (UNSUPPORTED_CONTENT)。
- 原因：llm-relay 构造 PiAiAdapter 时没传 resolveAttachments / resolveImageAccess，adapter.ts:398 直接抛错。
- 修复：packages/llm/llm-relay/src/index.ts 补 resolveAttachments: () => ctx.get("attachments") 与 resolveImageAccess（走 resolveImageAttachmentAccess + ctx.get("fs").processPathFromHostPath），tsconfig/package.json 补 dsh-attachment、dsh-fs 依赖。

## 品牌图标替换（鲸鱼 -> 云朵图标）
- 源图：根目录「解释更新商品的含义.png」，裁成圆角方块（去白边与右下水印）。
- 已替换：apps/desktop/resources/{icon,icon-macos,icon-windows}.png/.svg、tray-windows.ico；apps/web/public/favicon*.svg、website/public/favicon.svg。
- 界面：packages/client/ui-primitives/src/FishLogo.tsx 改为内嵌 128px PNG（侧栏/欢迎页品牌标记走它）。
- 未改：BrandWordmark.tsx 里的 deepseek 文字字标与徽章（OfficialBrandName 使用），以及 EmptyHero 的 HeroFish 动画兜底。

## IDE 面板（ui-editor）
- 已完成：workspace-files `write`；三栏 IDE；底部终端（`terminal.embedded` Factory，实现放在 terminal.tsx 内，因为包内动态 chunk 不能互相 require）；READMEs；store/hunks/terminal-controller/sidebar-terminal 测试。
- 已浏览器实测：文件树、底部终端出现 xterm。
- 已知与本改动无关：workspace-files 5 个 symlink 用例在 Windows EPERM 失败；relay-account 的 i18n/Model Experience 校验失败（未跟踪目录，非本次改动）；页面 `remote.session without inject` 来自 ui-model-selection。
- 未做：Agent 编辑后 diff 审阅的真实 Agent 流程未在浏览器实测。
- 修复：Agent 列用固定 phase=active（输入框钉在底部、对话区滚动）；agentBody 改 flex 列。
- 修复：点开文件后整页样式丢失——根因是 Monaco 的 editor.main 在包内产生 chunk 间同步 require，运行时模块表缺失，加载失败触发 removeOwnedStyles 清掉本包全部样式。现 src/client/monaco.ts 用 edcore.main + 13 种 basic-languages 打成单个自包含 chunk（新增语言在此登记）。
- 修复：.center 不再 composes column（产物里 display:flex 丢失导致编辑器高度 5px）。
- 修复：diff 审阅不再在顶部工具条里逐块铺按钮。hunks.ts 增加 mergeContext（相隔 <=6 行未变代码的改动并为一个块）；CodeEditor 用 Monaco view zone + createPortal 把「接受/拒绝」贴在每个块上方，并把 .view-zones 提到代码层之上（z-index 5 + pointer-events none，strip 设回 auto），否则按钮被 .view-lines 吞掉点击。顶部只留「全部接受/全部拒绝」+ 块数。
- 验证：探针文件 E:\devinhub官网\__ide-hunk-probe.py 造 2 块 diff -> blocks=2（L3/L15），点第一块接受后 -> 1 块；接受不改磁盘。探针已删除。

## 2026-11-25 IDE 日常编辑
- 普通编辑器支持代码折叠。首次打开其他文件后仍可回到原标签撤销。文件名、扩展名和脚本首行共同决定 Monaco 的语法与注释规则。
- 有未保存改动的标签提供保存并关闭、放弃和取消。覆盖版本冲突、连接失败、写入期间继续编辑、同路径重开、末尾换行与整轮审阅还原。调用关系见 [IDE 文件编辑、审阅与关闭](call-chains.md#ide-文件编辑审阅与关闭)。
- 已验证 IDE 包内 113 项测试、Chromium 上 8 项真实工作区回归、插件构建和 Host/Client 聚合类型检查。浏览器验证通过实际文件修改触发行内审阅，并通过逐块接受和拒绝返回普通编辑器。
- 全局 GUI 套件在测试装配解析 `@deepseek-ai/dsh-web-app` 和账号设置页快照处失败。
- 另有一项已复现的独立问题。Host 处理重命名期间若继续输入，旧路径标签可能在重命名成功后关闭，导致这段新输入丢失。

<a id="aurora-ui"></a>
## 2026-12-13 DevinHub 极光云境

[完整方案、取舍与维护者验收表](aurora-ui-plan-2026-12-13.md)。以下勾选仅表示源码实现和源码复核完成，不代表运行验收通过。测试、类型检查、lint、构建、打包及 Web 回放均由维护者执行。

- [x] 先存方案与任务，保留原有记录。
- [x] P0 品牌、主题与公共组件：源码与引用收尾。
  - [x] P0 公共菜单、右键、提示、确认框动效与减少动画。右键与下拉复用 MenuSurface；仅材质淡入，不移动锚点。确认框补读屏描述和短窗正文滚动。
  - [x] 浅深色语义色、主按钮轻动效、DevinHub 可见品牌和 Web 标题。
  - [x] 已核对深色覆盖、品牌尺寸与公共浮层；公共山峰数据与 favicon 源图逐字比对一致。
- [x] P0 启动、浏览器授权、按需激活与更新窗口。
  - [x] P0 Web 真实加载页补星空、云层与雪峰，保留进度和错误区域。装饰不占用读屏焦点，未知总数不报百分比。
  - [x] 桌面雪峰欢迎画稿、登录提示、主按钮与激活表单样式已写入。
  - [x] 真实插件加载页、欢迎页源码复核、普通及强制更新窗口样式已写入。
  - [x] 已核对真实加载进度、600×700 欢迎窗、signedIn 放行、原生窗控和 150ms 更新关闭时序；同步双语说明，GUI 待维护者验收。
- [x] P0 工作区、新会话、输入框；P1 对话与工具公共样式。
  - [x] P1 统一代码、终端和文件修改卡片的标题、边距与分隔。已核对 CodeToolbar、DiffBlock、TerminalBlock 和文件比较；保留行号、状态列与横向滚动。
  - [x] 雪峰首页、任务提问、五个真实草稿起点、输入框聚焦、侧栏新建和聊天气泡/过程间距已写入。
  - [x] 已核对草稿 revision、正文/附件/引用防覆盖、共享字体、README 与相关断言；文件/代码/终端沿用公共主题，不重写业务。
- [x] P0 模型直达、独立推理、紧凑计费列、静默更新。
  - [x] P0 修正渠道重试、目录错误来源及推理菜单状态，补回归用例源码。已核对加载、缓存与焦点调用链；用例未运行。
  - [x] 模型直接开列表、独立推理按钮、右列计费标识和 framework hook 注入已写入。
  - [x] 已核对既有链路：中继 Host 每 15 秒轮询，变化触发客户端目录刷新；不新增浏览器轮询。缓存刷新不显示初次加载条，失败保留上次目录。
  - [x] 键盘、品牌及草稿起点回归断言已同步/补写；未执行。
  - [x] 已核对模型直达、独立推理、首批目录到达的焦点、推理入口消失后的归焦和短窗滚动；同步组件与浏览器用例源码及交互文档，未执行。
- [x] P1 设置、账号及商城；P2 浮层与边界场景的源码范围。
  - [x] P1 侧栏和设置页共用退出确认，默认聚焦取消，失败可重试。回归用例未运行。
  - [x] P2 补网络状态、加载失败、文件面板及空态反馈。重连提示淡出时立即禁用；目录刷新失败标明上次结果，不把旧空目录当作本次结果。
  - [x] 主题微缩预览、窄屏设置导航、渠道卡片、账户/余额/商城换行和浅深色浮层已写入。
  - [x] 已同步中英文说明、主产品品牌、图标尺寸、直接颜色断言和确定性文字预期；保留模型/提供方身份、免费条件、倍率与权益/钱包语义。
- [x] 首轮源码交付检查：Git 差异/引用/文档核对；`git diff --check` 退出码 0；无删除文件，既有未跟踪生成物未清理或重建。
- [x] 第二轮源码与双语说明核对：复查模型缓存与重试、退出确认、启动进度、浮层和文件状态；`git diff --check -- .` 退出码 0。只同步可从源码确定的标题与错误文案，未录制或回放界面。
- [x] 第三轮源码修复与复核：
  - [x] 欢迎页：已登录冷启动直接进入；浏览器登录后有有效卡密时自动进入，否则保留「直接进入工作区」和「输入激活码」。表单可跳过激活，继续前复查 `signedIn`，手动关闭不视为继续。
  - [x] 登录反馈：区分授权超时、手动取消和网络错误；重试重置复制提示。忽略迟到的初读、命令响应和旧轮询，保护切换账号和激活草稿，失败后归焦。
  - [x] 模型搜索：目录 5→4、暂空、恢复或清空查询时保留编辑焦点；重新打开时按当前数量判断是否显示搜索。侧栏开合、手柄和右侧面板统一为 200ms，拖动与响应式折叠保留即时反馈。
  - [x] Windows 安装器中英文提示与 macOS 麦克风权限说明改用 DevinHub；保留 `productName`、包名、协议、注册项、安装路径和发布文件标识。
  - [x] 补写账号服务、桌面启动与 IPC、欢迎页、模型搜索、侧栏和品牌回归用例源码，同步双语文案、说明与方案。仅做源码和差异复核，`git diff --check -- .` 退出码 0。

### 待维护者验收

- [ ] 按[验收清单](aurora-ui-plan-2026-12-13.md#维护者验收清单)执行测试、类型检查、lint、构建、桌面打包和平台 GUI 验收；核对双语文档配对。
- [ ] Web 回放与布局/ARIA 审核：[首页预期](../snapshots/web/lifecycle-chrome/hero.expected.md)尚未包含「任务起点」分组及五个按钮，需对照[发送前采集点](../apps/web/tests/lifecycle-chrome.e2e.ts)实测；聊天、模型、账号及插件界面一并核对。未录制或刷新快照。
