# MCP 服务完整 CRUD 规格与实现设计

> 版本：1.3｜日期：2026-12-03｜状态：本机 MCP 服务已实现；连接认证调整为共享 Bearer token 的目标设计。
> 依赖：[需求文档](../requirement.md)、[架构说明](../architecture.md)、[扩展功能总则](README.md)、[AI 订阅助手规格](2-AI订阅助手规格.md)、[变更记录与安全撤销规格](6-变更记录与安全撤销规格.md)。

## 1. 决策摘要

Periodic 只提供 MCP，不提供独立 CLI。MCP 是面向 Claude、Cursor、Codex 等兼容客户端的唯一外部自动化入口。

首版采用由 Periodic App 本体托管的本机 Streamable HTTP MCP 服务：

- Periodic 必须正在运行；退出 App 即停止 MCP 服务。
- 服务只绑定 `127.0.0.1`，不监听局域网或公网地址。
- 默认端点为 `http://127.0.0.1:49373/mcp`，端口冲突时明确报错，不静默扫描或切换端口。
- App 继续持有唯一 `ModelContainer`、`DatabaseSession` 和业务写入权。
- MCP 不直接打开 SwiftData 文件，不执行 SQL，不操作 `ModelContext`，不访问任意文件或 URL。
- 服务提供 `readOnly`（只读版）与 `full`（完整版）两种全局访问模式；不是两个二进制、两个端口或两套实现。
- 只读版只暴露查询与无副作用的本地计算；完整版在同一查询能力上增加 CRUD 提案工具。新增、修改、删除必须在 Periodic 原生审批中心由用户批准，MCP 客户端不能代替用户批准或拒绝提案。
- 所有本机 MCP 客户端和 agent 共用一份共享 Bearer token；token 只负责认证，不表达调用方身份或独立权限。Periodic 的全局 `readOnly` / `full` 模式是唯一能力开关。

“完整 CRUD”在本规格中表示：当前正式数据模型中的全部用户可管理业务实体，都能通过 MCP 查询，并能由 MCP 发起新增、修改和删除提案；不表示暴露底层数据库、任意字段覆盖或无确认写入。

两种模式共用同一 MCP 协议、DTO、查询服务、共享 Bearer token、端点和发布版本。`readOnly` 是完整版的严格子集；切换全局模式只改变可见和可调用的工具，不改变数据库 schema、端口、token 值或查询结果语义。

## 2. 目标与非目标

### 2.1 目标

- 让兼容 MCP 的 AI 客户端结构化查询 Periodic 数据，不依赖屏幕读取或数据库文件。
- 覆盖订阅、周期、付款、自建模板、自定义分类和内置模板分类覆盖的完整业务 CRUD。
- 支持停用、恢复、续费等不能安全表达为普通字段覆盖的正式领域命令。
- 所有写入复用正式领域校验、revision、事务、图片生命周期、通知核对和刷新流程。
- 对全局访问模式、连接 token 和工具能力实施最小权限；模式或 token 变化在下一次请求立即生效。
- 写入具有可预览、可拒绝、可过期、可检测冲突、可审计和可幂等重试的明确语义。
- 使用稳定、版本化、机器可读的 JSON 契约和错误码。
- MCP 服务失败不得影响 App 的普通离线使用，也不得损坏或清空正式数据。

### 2.2 非目标

- 不提供 CLI、Shell 命令或 MCP 到 CLI 的转发层。
- 不提供远程 MCP、局域网访问、账号、云中继或端口映射。
- 不暴露 SQL、SwiftData schema、数据库路径、`ModelContext`、任意 selector 或任意文件访问。
- 不允许客户端自行提交已经准备的数据库事务，也不提供 MCP 远程批准、永久 `--yes`、`force` 或跳过原生确认能力。
- 不把订阅备注、付款备注、图片二进制或本地路径默认发送给 MCP 客户端。
- 不把当前设置、周期报价和实际付款互相推导或覆盖。
- 不把内置模板内容变成可编辑数据；只允许读取及修改其本地分类覆盖。
- 不通过 MCP 修改系统通知权限、语言、外观、汇率偏好、窗口状态、MCP 自身权限或认证令牌；费用换算只能读取本地汇率缓存，或在客户端具备独立权限且请求明确指定时刷新参考汇率。
- 不为尚未实现的试用计划、取消计划、续费意图和变更记录提供占位工具或假成功结果。
- 除受控 Apple Search 图标搜索外，不在首版提供图片识别、文件系统 roots、任意 URL 下载或其他远端品牌图标抓取。

## 3. 数据范围与 CRUD 矩阵

首版只覆盖当前 `AppSchemaV7` 及正式文件存储中已经实现的用户业务数据。

| 业务对象 | Create | Read | Update | Delete | 说明 |
| --- | --- | --- | --- | --- | --- |
| 订阅 | 支持 | 支持 | 支持 | 支持 | 包含当前计费、提醒、拼车配置、图标引用 |
| 周期记录 | 支持 | 支持 | 支持 | 支持 | 只表达使用周期和报价，不代表付款 |
| 付款记录 | 支持 | 支持 | 支持 | 支持 | 只表达实际付款，可关联周期 |
| 自建模板 | 支持 | 支持 | 支持 | 支持 | 不包含订阅日期、历史和私人备注 |
| 自定义模板分类 | 支持 | 支持 | 支持 | 支持 | 删除后关联模板与覆盖回到“其他” |
| 内置模板 | 不支持 | 支持 | 不支持 | 不支持 | 随 App 分发，只读 |
| 内置模板分类覆盖 | Upsert | 支持 | 支持 | Reset | 按内置模板稳定 key 管理 |
| 订阅/模板图标 | 随父对象 | 只读元数据 | 保留、移除、选择本地图片或受控 Apple 图标 | 随引用回收 | 不向 MCP 返回二进制、路径或任意远端 URL |
| 付款截图 | 随付款 | 只读元数据 | 追加、移除、重排 | 随引用回收 | 本地文件选择在 Periodic 确认界面完成 |
| 拼车配置与周期快照 | 随订阅/周期 | 支持 | 随父对象 | 随父对象 | 不作为独立实体暴露 |
| 应用设置与系统权限 | 不支持 | 仅能力摘要 | 不支持 | 不支持 | 防止 MCP 修改自身权限或系统状态 |
| `.periodicdata` 数据包 | 不支持 | 不支持 | 不支持 | 不支持 | 继续只通过设置中的原生导入导出流程 |

生命周期计划、变更记录和安全撤销落地后，必须先完成对应正式领域 Service，再通过工具目录版本增加 MCP 能力。MCP 不得先行实现平行数据模型。

## 4. 核心业务不变量

MCP 和 App UI 使用同一组业务规则，MCP 不获得例外：

- 管理状态与按日期派生的到期状态分离；停用不等于过期。
- 周期订阅与终生购买使用明确枚举。终生项目没有到期日、周期月数、续费或提醒。
- 当前价格、周期报价和实际付款是不同事实，任何写入都不得互相伪造。
- 金额输入使用十进制字符串和 ISO 4217 币种，转换为最小货币单位；允许零，不允许负数、超精度或溢出。
- 不跨币种合计，不隐式换汇。
- 业务日期统一使用 `YYYY-MM-DD` 本地 Gregorian 日历日；到期日当天有效，次日过期。
- 修改订阅不隐式创建付款；修改周期不改写付款快照；修改付款不回退当前订阅日期。
- 新建订阅只有当前起止完整时才按正式规则生成 initial 周期；可选首次付款必须与订阅在同一事务提交。
- 续费必须使用正式续费命令，在同一事务更新当前周期、创建 renewal 周期和付款，并检查原 revision 与原到期日。
- 删除订阅必须先重新计算级联影响，再原子删除周期、付款、拼车记录和附件关系。
- 删除周期默认解除付款关联并保留付款；删除付款不删除周期。
- 删除自定义分类不删除模板，关联模板和内置模板分类覆盖回到“其他”。
- 所有更新和删除都要求 expected revision；任何冲突都拒绝强制覆盖。
- 客户端不能指定 `createdAt`、`updatedAt`、revision、派生状态或持久化资源引用。

## 5. 用户场景

### 5.1 查询

用户可以让 MCP 客户端完成：

- 按名称、管理状态、到期状态、服务分类、计费类型、币种或是否拼车搜索订阅，并可按服务分类、计费类型、管理状态、到期状态或币种分组；
- 查看单条订阅及当前 revision、提醒开关、提醒提前天数和提醒时间；
- 查看其全部周期日志和付款历史，并对周期日志执行新增、修改和删除提案；
- 查询未来 7、15、30 天到期项目；
- 查询与首页相同口径的总订阅、当前有效、已过期、待续费、各状态分类、分币种预估和基准币种近似换算；
- 查询自建与内置模板、分类和分类覆盖，并从选定模板生成新订阅提案；
- 使用有效共享 token 读取备注、付款备注、拼车成员、账号标识、管理网址和附件元数据边界内的字段；
- 在全局模式为 `full` 且由用户明确要求时搜索 Apple 图标候选，或在原生确认界面选择本地图片。

### 5.2 新增

用户可以描述一条新订阅，或指定内置/自建模板后补充真实金额、日期和提醒。MCP 生成结构化提案，Periodic 展示模板来源、名称、计费类型、金额、币种、日期、提醒、拼车、图标、将生成的 initial 周期和可选首次付款。模板只负责预填；用户在 App 中确认后才提交。

### 5.3 修改

MCP 必须先读取对象与 revision，再提交字段级 patch。Periodic 显示 before/after、自动清空字段、历史策略、附件变化和警告。确认期间 revision 变化时，提案作废并要求重新读取。

### 5.4 删除

删除订阅、周期、付款、模板或分类都先生成影响预览。订阅删除展示级联记录数和本地资源影响；周期删除展示关联付款数；分类删除展示将回到“其他”的模板与覆盖数量。

### 5.5 批量确认与回执

提案创建后出现在 Periodic 的“MCP 待确认”中心。用户可在同一窗口切换全部待确认项，单项或批量批准/拒绝；MCP 客户端只能通过操作状态工具取得真实回执，不能批准或拒绝提案。模型生成的自然语言不能冒充提交成功。

## 6. 运行架构

```text
MCP Client
    │ Streamable HTTP + 共享 Bearer token
    ▼
PeriodicMCPHTTPServer（仅 127.0.0.1）
    ▼
MCPProtocolRouter / ToolCatalog / Authorization
    ├──→ PeriodicAutomationQueryService
    └──→ MCPMutationProposalService
              │
              ▼
       MCPApprovalCenter（MainActor）
              │ 用户原生确认
              ▼
       正式 Domain Service / Use Case
              ▼
       DatabaseSession / Store / Asset Store / Notifications
```

### 6.1 唯一数据库所有者

- MCP Server 与 Periodic UI 运行在同一 App 进程。
- 所有 Store 继续共享 App 启动时创建的同一个 `DatabaseSession`。
- MCP 网络层不得构造第二个 `ModelContainer`、`ModelContext` 或 Store executor。
- MCP 请求不得把 SwiftData 实体跨 actor 或跨协议边界传递，只传 `Sendable` DTO。
- 正式写入仍通过同步 Store actor 方法完成 revision 检查、修改与 `save()`，中间不得出现 suspension point。

### 6.2 App 运行要求

- App 未运行时端点不存在，客户端得到连接失败；不启动独立 helper，不直接打开数据库。
- 设置页提供“登录后启动 Periodic”建议，但首版不自动注册登录项。
- App 进入退出流程时停止接收新请求，取消只读任务，拒绝新提案；已经开始的数据库事务完成或回滚后再关闭服务。
- 自动更新重启前，存在待确认提案或正在执行的 MCP mutation 时纳入 `ApplicationTerminationGuard`。

### 6.3 Actor 与并发边界

- `MCPServerController` 在 `MainActor` 管理启停、端口状态和用户可见错误。
- HTTP 监听、鉴权、JSON 解码和限流在独立 actor/事件循环执行，不阻塞主线程。
- `PeriodicAutomationQueryService` 和 `MCPMutationProposalService` 接收 `Sendable` 请求值。
- 原生确认状态由 `MCPApprovalCenter` 在 `MainActor` 管理。
- 客户端断开或关闭 SSE 只取消尚未提交的查询/提案准备；已确认并进入同步数据库提交的操作不可在中途留下部分写入。

## 7. MCP 传输与协议要求

### 7.1 协议版本

- 服务原生支持 MCP `2026-07-28` 的 `server/discover`，并兼容标准 Streamable HTTP 客户端使用的 `2025-06-18` `initialize` 生命周期。
- 首个 `initialize` 从 `params.protocolVersion` 协商版本，不要求 `MCP-Protocol-Version` header；后续标准请求可携带协商后的 `MCP-Protocol-Version`。
- 不要求非标准 `Mcp-Method` 或 `Mcp-Name` header；method 和工具名只以 JSON-RPC body 为准。若 header 与 body 同时提供版本且冲突，则明确拒绝。
- 不支持的版本返回规范定义的协议错误，不猜测执行；真实客户端兼容需列入支持矩阵并回归测试。

### 7.2 HTTP 端点

- 单一 MCP 路径：`POST /mcp`。
- 默认绑定：`127.0.0.1:49373`。
- 不绑定 `0.0.0.0`、`::`、局域网地址或 Bonjour。
- 首版不提供 GET SSE 端点，不使用已移除的协议级 session。
- 简单请求返回 `application/json`；需要进度时可返回请求范围内的 `text/event-stream`。
- 关闭请求对应的 SSE 流必须取消仍可取消的工作并释放资源。
- 单个请求体上限 1 MiB；超过限制返回 `REQUEST_TOO_LARGE`，因此图片二进制不得放入工具参数。
- 单个响应正文上限 1 MiB；列表必须分页，不能截断成看似完整的结果。

### 7.3 Origin、Host 与浏览器请求

- 每个请求都校验 Host，只接受当前配置端口上的 `127.0.0.1` 或 `localhost`。
- `/mcp` 不允许任何带 `Origin` 的浏览器请求；原生 MCP 客户端通常不发送 `Origin`。
- `/mcp` 不提供浏览器授权页面，也不接受浏览器跨源调用；连接凭据只能由用户在 Periodic 设置中生成。
- 未来若支持浏览器客户端，必须由用户为具体 Origin 显式建立 allowlist；不支持通配符。
- Origin 或 Host 不合法返回 HTTP 403，不进入 JSON-RPC 路由。

### 7.4 网络权限

实现该功能需要为 App Sandbox 增加：

```xml
<key>com.apple.security.network.server</key>
<true/>
```

该 entitlement 只用于本机 MCP 监听。实现前必须同步工程配置、发布说明和隐私说明；规格获批不等于允许顺手开放远程监听。

## 8. 连接认证与全局权限

### 8.1 启用原则与模式

- MCP 服务默认关闭；用户在设置中明确启用后才启动监听。
- 全局访问模式默认 `readOnly`，可选 `readOnly` 或 `full`；它是所有 MCP 请求唯一的能力开关。
- 启用服务不自动创建凭据。用户在设置页生成一份共享 Bearer token，再将端点和 token 配置到本机 MCP 管理器。
- 所有本机 MCP 客户端和 agent 共用该 token，不按 Codex、Claude、Tern 或对话会话分别授权，也不维护 `.codex`、`.claude` 等调用方目录。
- 共享 token 只证明调用方持有本机用户配置的秘密，不证明具体进程、模型、agent 或对话身份；审计和提案归属只能标记为当前共享凭据代次。
- 将全局模式从 `full` 降为 `readOnly` 时，立即隐藏写提案工具、拒绝新写提案，并使所有尚未执行的待确认提案变为 `rejected`，原因 `ACCESS_MODE_DOWNGRADED`。
- 从 `readOnly` 升为 `full` 只开放提案能力，不自动恢复旧提案，也不允许无原生确认写入。

### 8.2 共享凭据与七天滑动有效期

- token 使用安全随机数生成至少 256 bit，使用 base64url 文本表示；同一时刻只存在一份有效共享 token。
- 原始 token 只在生成或重新生成时展示一次。Periodic 将 SHA-256 摘要、凭据代次 ID、创建时间、最后使用时间、到期时间或撤销 tombstone 写入 App Sandbox 内权限为 `0600` 的独立凭据状态文件；不进入 SwiftData、UserDefaults、`.periodicdata`、日志、崩溃信息或普通诊断。
- 凭据状态使用同目录临时文件执行写入、同步和原子替换，耐久提交成功后才更新 actor 内存；生成、续期、到期和撤销失败必须保留上一代有效状态并向用户报错。旧 `UserDefaults` 摘要只在升级时迁移一次并删除。
- 用户可将原始 token 保存到 MCP 管理器的安全配置；需要文件方式时，只通过用户明确选择的保存位置导出一份权限为 `0600` 的共享凭据文件，不在源码仓库、App 包内或每个 agent 目录复制 token。
- 新 token 的 `expiresAt` 初始为生成时间加 7 天。每次 Bearer token 成功认证后，把 `lastAccessedAt` 更新为当前时间，把 `expiresAt` 延长为当前时间加 7 天，并立即持久化摘要元数据；token 字符串本身不轮换，因此已配置客户端不会因续期断开。
- 只有成功认证才能续期；缺失、错误、已撤销或已过期 token 均不续期。请求在认证后发生协议或业务错误仍视为本次凭据已使用。
- 每次成功认证都立即持久化续期状态，确保 App 重启后仍以最后一次成功认证计算七天有效期；异常退出不得回退到更早的到期时间，也不得使已撤销、已过期或旧代次 token 恢复。
- 连续 7 天没有成功认证后，凭据过期并返回 HTTP 401；过期 token 不会因再次请求自动恢复，用户必须在设置页重新生成并更新 MCP 管理器配置。
- 重新生成会创建新的凭据代次和 token，旧 token 在下一请求立即失效；撤销会删除当前摘要。重新生成、撤销或到期都使该凭据代次尚未执行的待确认提案失效。
- 认证使用固定时间摘要比较。无凭据、错误、撤销和过期统一返回 `WWW-Authenticate: Bearer realm="Periodic"`，响应正文不得泄露 token 是否曾存在；内部可使用 `CREDENTIAL_EXPIRED` 区分到期以支持设置页诊断。

### 8.3 设置页与配置交付

- 未生成凭据时显示“未配置”；MCP listener 可以运行，但所有 `/mcp` 请求返回 401。
- 生成后显示状态、创建时间、最后使用时间和服务端到期时间。到期时间随有效请求更新，不从导出的静态文件反向读取。
- 首次生成和重新生成时提供一次性 token、MCP 地址和通用 HTTP 配置；关闭展示后不能恢复原始 token，只能重新生成。
- 显式复制或导出必须由用户触发，并提示 token 可访问全部当前 MCP 能力；不得自动写剪贴板、日志、通知或分析数据。
- 设置页提供“重新生成”和“撤销”。两者都要说明现有客户端将立即断开、需要更新配置，并拒绝尚未执行的待确认提案。
- 不再显示“待连接请求”“已授权应用”或 OAuth scope；设置页只管理一份共享凭据和一个全局访问模式。

### 8.4 旧 OAuth 数据迁移

- 这是干净切换，不保留 OAuth 兼容路由、动态注册、PKCE、授权码或 token 兑换端点。
- 升级时删除旧 `mcpOAuthRegistrations` 和每客户端 `mcpClients` 记录，旧 OAuth access token 全部失效；由于旧记录只保存摘要，不能自动合并或恢复成共享 token。
- 继续保留 MCP 启用状态、端口和全局访问模式；用户需在设置页生成新的共享 token。
- 升级清理必须拒绝旧客户端尚未执行的待确认提案，且只执行一次；不得删除业务数据、改变数据库 schema 或静默降低全局模式。

### 8.5 两种访问模式

| 模式 | UI 名称 | 可用能力 | 禁止能力 |
| --- | --- | --- | --- |
| `readOnly` | 只读版 | 查询订阅/周期日志/付款/模板/分类、临期、首页总览、原币种预估和当前规格允许的备注及访问元数据；默认只用缓存汇率 | 所有 `periodic_prepare_*`、待确认提案创建、业务写入、本地文件选择、Apple 图标下载落盘 |
| `full` | 完整版 | 只读版全部能力，加订阅/周期日志/付款/模板/分类 CRUD 提案、停用/恢复、续费、从模板新增和图标选择 | SQL、MCP 远程批准、无用户原生确认写入、永久自动批准、系统权限修改、任意文件/URL、远程访问 |

只读版的严格定义是“不得改变正式业务数据或受管文件”。`periodic_search_apple_icons` 会发起网络请求且生成选择 token，因此只在 `full` 模式可见；`periodic_get_overview` 的 `cachedOnly` 仍属于只读，`refreshIfNeeded` 只在 `full` 模式可用。

`periodic_get_operation` 在只读模式仍可读取全局降权前已经完成的短期回执，但不能继续等待中或创建新提案。所有 agent 共用一份凭据，因而也共享 operation 可见范围、并发和速率配额；产品不声称能按 agent 归因。

### 8.6 全局能力边界

- 工具列表只按当前全局模式生成；token、调用方名称、环境变量、工具参数和 prompt 都不能扩大能力。
- `readOnly` 暴露全部允许的读取权限；`full` 在其上增加提案和受控副作用权限，不再维护第二套每客户端 scope。
- 权限或全局模式在请求处理中变化时，执行前重新加载并拒绝已不允许的调用。
- MCP 不提供 `periodic_approve_operations`、`periodic_reject_operations` 或等价远程批准工具；所有正式写入只能由 Periodic 原生界面确认。

### 8.7 资源限制

- 共享 token 最多 4 个并发请求；所有 agent 合计使用同一配额。
- 同一共享凭据在任意连续 60 秒内最多发起 120 个请求，读取和写提案共用额度。因频率或并发超限被拒绝的请求不消耗额度。
- 所有客户端共享 100 个待确认名额。提案进入执行、被拒绝、发生冲突或过期即释放名额。队列满时，新提案返回 `PROPOSAL_QUEUE_FULL`，该次请求仍计入总额度。原样重试仍可取得已有提案或回执，查询不受队列容量影响。
- HTTP 层最多保留 32 条连接；读取完整请求和发送响应各限 15 秒。超量连接直接关闭，不占用已认证请求配额。
- 列表默认 50 条，客户端可请求 1 至 100 条。
- 频率或并发超限时通过 `retryAfterMilliseconds` 提示重试时间。队列满时需先处理待确认项或等待提案过期。

当前凭据和资源服务器同在 Periodic App 内，只服务本机客户端。`stdio` 不在当前实现范围；只有真实客户端兼容测试证明 Streamable HTTP 不可用时，才评估只做协议转发、不接触数据库的轻量桥接器。

## 9. 通用数据契约

### 9.1 版本

所有工具结果包含：

```json
{
  "schemaVersion": 1,
  "datasetID": "UUID",
  "datasetRevision": "decimal-string"
}
```

- `schemaVersion` 是 MCP DTO 版本，不等于 SwiftData schema 版本。
- `datasetID` 防止恢复、切库或未来 iCloud 数据集切换后复用旧 proposal/cursor。
- `datasetRevision` 每次正式业务 mutation 成功后递增。
- `Int64` revision 在 JSON 中使用十进制字符串，避免不同客户端的整数精度差异。
- 写入已提交、但无法读取最新数据集 revision 时，决策工具仍返回各项真实结果，外层 `datasetRevision` 为 `null`；成功回执内的 revision 可省略。不要因此重试写入。

### 9.2 日期与时间

- 业务日期：严格 `YYYY-MM-DD`。
- 审计时间及操作过期时间（如 `createdAt`、`updatedAt`、`expiresAt`）：RFC 3339 UTC 字符串，以 `Z` 结尾；不返回 Foundation 数值时间戳。
- 客户端不得提交带时区的业务日期。
- 非法日期、闰年错误和不存在的月份日期直接拒绝。

### 9.3 金额

工具输入：

```json
{
  "amount": "12.34",
  "currency": "CNY"
}
```

工具输出同时提供：

```json
{
  "amount": "12.34",
  "minorUnits": "1234",
  "currency": "CNY",
  "scale": 2
}
```

客户端不能直接提交 `minorUnits` 或 `scale`。服务端使用正式 `Money.parse` 校验币种精度、非负值和 `Int64` 溢出。

### 9.4 Patch

更新工具使用字段级 `changes`：

- 字段缺失表示保持不变；
- nullable 字段显式 `null` 表示清空；
- 非 nullable 字段传 `null` 返回 `INVALID_FIELD_VALUE`；
- 未知字段由 JSON Schema 拒绝，所有对象默认 `additionalProperties: false`；
- 客户端必须提交 `expectedRevision`，不能只按名称更新。

Swift 解码层使用能区分 missing、null 和 value 的 `PatchField<Value>`，不能用普通 `Optional` 丢失语义。

### 9.5 分页与游标

业务列表工具也采用 opaque cursor：

```json
{
  "items": [],
  "nextCursor": "opaque-or-null"
}
```

游标完整性由 HMAC 或 AEAD 保护，至少绑定：

- 共享凭据代次 ID；
- dataset ID 与 dataset revision；
- 工具名；
- 筛选和排序参数摘要；
- 最后一个稳定排序键；
- 5 分钟过期时间。

数据变化后继续使用旧游标返回 `CURSOR_STALE`，不混合两个快照。客户端不能解析、修改或跨工具复用游标。

## 10. 工具目录

工具名称以 `periodic_` 开头，顺序固定。首版不提供 generic `execute`、generic `update_entity` 或任意 batch 工具。

### 10.1 系统与状态

| 工具 | 权限 | 说明 |
| --- | --- | --- |
| `periodic_get_capabilities` | 已认证 | 返回服务版本、DTO 版本、当前全局模式、数据范围和枚举 |
| `periodic_get_operation` | 已认证 | 查询当前共享凭据代次的写提案状态与真实回执；只读版仅可读取已完成短期回执 |

`periodic_get_capabilities` 只返回稳定业务枚举和能力，不返回数据库路径、token、凭据摘要或内部 schema。

### 10.2 读取工具

| 工具 | 权限 | 主要输入 | 输出 |
| --- | --- | --- | --- |
| `periodic_search_subscriptions` | `records.read` | 关键词、订阅筛选、排序、`pageSize`、`cursor` | 分页订阅列表与 revision |
| `periodic_get_subscription` | `records.read` | subscriptionID、字段范围 | 当前订阅详情、提醒设置与 revision |
| `periodic_get_upcoming` | `records.read` | `days`（7/15/30）、`referenceDate`、`pageSize`、`cursor` | 分页临期列表，`data.items` 与 `data.nextCursor`；游标绑定日期、天数和页大小 |
| `periodic_get_overview` | `records.read` | referenceDate、可选 baseCurrency、ratePolicy | 首页数量、状态分组、预估、换算与汇率披露 |
| `periodic_list_periods` | `records.read` | 可选 subscriptionID、起止日期、类型、来源、付款关联、日期覆盖、排序、分页 | 全库或单订阅的周期日志 |
| `periodic_get_period` | `records.read` | subscriptionID、id | 单条周期日志详情 |
| `periodic_list_payments` | `payments.read` | 可选 subscriptionID、订阅名称与分类、付款日期、币种与金额、类型、备注、附件、周期关联、排序、分页 | 全库或单订阅的实际付款 |
| `periodic_get_payment` | `payments.read` | subscriptionID、id | 单笔付款详情 |
| `periodic_list_templates` | `records.read` | 来源、名称与别名、分类、计费类型、周期、币种、是否设置价格、分页 | 内置与自建模板 |
| `periodic_get_template` | `records.read` | stable template key | 模板详情 |
| `periodic_search_apple_icons` | `appleIcons.search` | term、country、limit | Apple 图标候选和短期 selection token |
| `periodic_list_template_categories` | `records.read` | cursor | 自定义分类与 revision |
| `periodic_list_builtin_category_assignments` | `records.read` | cursor | 内置模板分类覆盖 |

查询工具返回原始事实和必要派生字段，但派生字段标记为 `derived`，不能作为后续 update 的输入基线。

### 10.3 订阅写提案

| 工具 | 说明 |
| --- | --- |
| `periodic_prepare_create_subscription` | 空白新建订阅，可同事务生成 initial 周期和可选首次付款 |
| `periodic_prepare_create_subscription_from_template` | 从稳定模板 key 预填并用用户输入覆盖，生成新订阅提案 |
| `periodic_prepare_update_subscription` | 字段级更新，包含提醒和图标；显式选择 `currentOnly` 或 `appendPeriodRecord` 周期日志策略 |
| `periodic_prepare_set_management_state` | 停用或恢复一条或多条订阅 |
| `periodic_prepare_renew_subscription` | 正式续费命令，原子更新当前周期并生成周期日志与付款 |
| `periodic_prepare_delete_subscriptions` | 单条或批量删除，必须返回级联预览 |

创建订阅时 ID 由服务端生成。调用方可提供 `idempotencyKey`，但不能提供实体 UUID。从模板新建必须提交 template key；自建模板同时绑定 expected template revision，内置模板绑定当前 catalog version，模板变化后旧提案失效。

### 10.4 周期写提案

| 工具 | 说明 |
| --- | --- |
| `periodic_prepare_create_period` | 新增 manual 周期日志，可选同事务登记付款 |
| `periodic_prepare_update_period` | 纠正周期日志日期、类型、报价、备注和拼车快照，不修改付款快照 |
| `periodic_prepare_delete_period` | 删除周期日志并解除付款关联，付款默认保留 |

MCP 不能伪造 `initial` 或 `renewal` source；这两种来源只能由订阅创建或正式续费命令生成。

### 10.5 付款写提案

| 工具 | 说明 |
| --- | --- |
| `periodic_prepare_create_payment` | 补录 manual 付款，可关联同订阅周期 |
| `periodic_prepare_update_payment` | 纠正付款日期、金额、周期快照、备注和附件关系 |
| `periodic_prepare_delete_payment` | 删除付款并清理不再引用的截图 |

MCP 不能通过普通付款工具创建 `initial` 或 `renewal`；对应事实只能由订阅创建或续费事务生成。

### 10.6 模板与分类写提案

| 工具 | 说明 |
| --- | --- |
| `periodic_prepare_create_template` | 新建自建模板 |
| `periodic_prepare_update_template` | 更新自建模板 |
| `periodic_prepare_delete_template` | 删除自建模板，不修改已创建订阅 |
| `periodic_prepare_create_template_category` | 新建自定义分类 |
| `periodic_prepare_update_template_category` | 重命名自定义分类 |
| `periodic_prepare_delete_template_category` | 删除分类并预览回到“其他”的影响 |
| `periodic_prepare_assign_builtin_template_category` | 创建或替换内置模板分类覆盖 |
| `periodic_prepare_reset_builtin_template_category` | 删除本地覆盖，恢复内置分类 |

## 11. 查询语义

### 11.1 列表搜索

#### 订阅搜索

`periodic_search_subscriptions` 的筛选条件均可省略。不同条件同时满足，同一数组内任一值匹配即可，空数组不限制结果。布尔值 `false` 明确筛选关闭或不存在的项目。

| 参数 | 语义 |
| --- | --- |
| `query`、`noteQuery` | 前者搜索名称、分类代码或账号标识，后者只搜索订阅备注。均去除首尾空白、忽略大小写、按子串匹配。 |
| `managementStates`、`billingKinds`、`categories` | 按管理状态、计费类型、服务分类代码筛选。 |
| `currencies` | 当前报价的三字母币种代码，忽略大小写。历史付款币种不参与。 |
| `hasSharing`、`automaticallyRenews`、`reminderEnabled` | 是否拼车、是否开启服务商自动续费、是否开启到期提醒。 |
| `expiryStatuses` | `future` 未来到期、`dueToday` 当天到期、`expired` 已过期、`unknownDate` 周期订阅日期未知、`lifetime` 终生。与管理状态独立。 |
| `minRemainingDays`、`maxRemainingDays` | 允许只指定一端，两端均包含。当天为 0，逾期为负数。指定任一端时排除终生及日期未知项目。下限大于上限返回 `INVALID_FIELD_VALUE`。 |
| `isPendingRenewal` | 与应用待续费列表一致，启用中的自动续费周期订阅在到期当天及逾期后待确认。 |
| `referenceDate` | 日期计算基准日，默认本地今天，使用 `YYYY-MM-DD`。 |
| `sort`、`direction` | 按 `updatedAt`（默认）、`name` 或 `expiry` 排序，方向为 `ascending` 或 `descending`（默认）。到期日为空的记录始终置后。 |

例如 `{"managementStates":["active"],"expiryStatuses":["dueToday"]}` 对应提醒中心的今日到期，包含已关闭提醒的项目。`{"categories":["vps"],"currencies":["CAD"],"minRemainingDays":0,"maxRemainingDays":7}` 查询今天至七天后到期、以加元报价的 VPS。

筛选在分页前完成。继续翻页时保留原筛选、排序和页大小，涉及日期的查询跨日时使用相同的显式基准日或重新查询第一页。

#### 消费、周期和模板搜索

三个列表均先筛选再分页。数组内任一值匹配即可，空数组不限，不同条件同时生效。翻页时携带 `cursor` 并保持筛选、排序和 `pageSize` 一致。消费和周期列表省略 `subscriptionID` 时查全库，传入时只查该订阅，单条详情仍需提供 `subscriptionID` 和 `id`。两类历史默认按 `createdAt` 升序，`direction` 可选 `ascending` 或 `descending`，同值依次由创建时间、UUID 确定顺序。日期使用本地 `YYYY-MM-DD`，范围可只给一端，首尾均包含，反向范围返回 `INVALID_FIELD_VALUE`。

**`periodic_list_payments` 消费记录**

| 参数 | 含义 |
| --- | --- |
| `query`、`categories` | 当前订阅名称的关键词和服务分类代码，名称和分类变更会影响搜索。 |
| `paymentDateFrom`、`paymentDateTo` | 实际付款日期范围。 |
| `currencies`、`minAmount`、`maxAmount` | 使用付款时的币种和实付金额，金额为非负十进制字符串，包含上下限。按金额筛选或排序时 `currencies` 必须指定一种币种，不换汇。超出币种精度或存储范围返回 `INVALID_MONEY`。 |
| `kinds`、`noteQuery` | `initial`、`renewal`、`manual`，以及付款备注关键词。 |
| `hasAttachments`、`hasPeriod` | 是否有付款附件、是否设置了 `periodRecordID`。仅有覆盖日期不算关联。 |
| `sort` | `createdAt`、`paymentDate` 或 `amount`。 |

例如 `{"categories":["vps"],"paymentDateFrom":"2026-01-01","paymentDateTo":"2026-12-31","currencies":["CAD"],"sort":"amount","direction":"descending","pageSize":10}` 查询当年加元实付最高的十笔 VPS 消费。使用名称或分类筛选时，`invalidRecordCount` 同时计入查询范围内读取失败的订阅记录。指定 `subscriptionID` 后，其他订阅损坏不影响该订阅的结果和完整性标记。

**`periodic_list_periods` 周期日志**

| 参数 | 含义 |
| --- | --- |
| `startFrom`、`startTo`、`endFrom`、`endTo` | 分别限制开始日和结束日，限定结束日时排除无结束日的记录。 |
| `billingKinds`、`cycleMonths`、`sources` | 历史计费类型 `recurring` 或 `lifetime`，周期月数数组，记录来源 `initial`、`renewal`、`manual` 或 `legacy`。 |
| `hasPayment` | 同一订阅下是否有付款通过 `periodRecordID` 关联此周期，关联多笔也只返回一条周期。 |
| `isCurrent`、`referenceDate` | 是否覆盖基准日，默认本地今天。按历史起止日判断，重叠区间可同时匹配。无结束日的终生记录从开始日起覆盖，周期型缺结束日时无法确认覆盖。 |
| `sort` | `createdAt` 或 `start`。 |

例如 `{"isCurrent":true,"referenceDate":"2026-12-15","hasPayment":false,"sort":"start"}` 查询覆盖指定日期且没有关联付款的周期。

**`periodic_list_templates` 模板**

- `query` 匹配名称或别名，`source` 可选 `all`、`builtin`、`user`。按名称升序，同名按稳定模板键排列。
- `categories` 和 `customCategoryIDs` 共同指定可接受的分类，匹配任一即可。按覆盖后的生效分类筛选，自定义分类不计入内置 `other`。
- `billingKinds`、`cycleMonths`（正整数数组）、`currencies` 筛选模板建议的计费类型、周期月数和币种。`hasPrice` 判断是否填了建议金额，零元也算已填，未填金额仍可按币种查询。

例如 `{"source":"user","billingKinds":["recurring"],"cycleMonths":[1,12],"currencies":["USD"],"hasPrice":false}` 查找尚未设置价格的美元月付或年付自建模板。

### 11.2 首页总览与费用换算

`periodic_get_overview` 必须复用 `SubscriptionAnalytics` 和首页正式口径，不在 MCP 层重新实现近似规则：

- `totalCount` 是全库订阅数；状态桶包含有效周期、有效终生、已过期、已停用和 active 但日期未知的周期订阅，五项之和必须等于总数；
- `effectiveCount` 是有效周期与有效终生之和；有效周期为 active recurring 且到期日不早于 reference date，有效终生为 active lifetime；
- `expiredCount` 只统计 active recurring 且到期日早于 reference date，不把 inactive 混入过期；
- `pendingRenewalCount` 复用服务商自动续费待处理规则；
- 费用预估只统计有效周期订阅且周期月数合法；终生、停用、已过期和日期未知项目不参与；
- `currencyForecasts` 按原币种返回月均、年化和参与条目数，永不跨币种直接相加；
- 可按 service category 返回同币种年化分组，混合币种分类仍保留各原币种明细；
- 不继承表格或时间轴窗口筛选，reference date 默认今天，也可由调用方显式提供以得到确定性结果。

换算规则：

- `baseCurrency` 缺省时使用当前汇率设置中的基准币种，但工具不得修改该偏好；
- `ratePolicy=cachedOnly` 为默认，只使用本地 Frankfurter 缓存；仅包含基准币种时使用 identity quote；
- `ratePolicy=refreshIfNeeded` 需要 `exchangeRates.refresh` 权限，只在缓存不可用或过期时通过现有 `FrankfurterExchangeRateClient` 请求币种代码；不发送名称、金额、备注或付款；
- 换算结果返回 `approximateMonthlyTotal`、基准币种、汇率数据日期、source 和 `isStale`，必须明确标记为“约值”；
- 任一参与币种缺少有效汇率时，不返回部分跨币种合计；近似总额为 null，并返回 `conversionStatus=unavailable`，原币种预估仍完整可用。

### 11.3 模板新建语义

`periodic_prepare_create_subscription_from_template` 必须先解析稳定 template key：

- 内置模板提供名称、分类、图标、建议计费类型、建议周期、可选建议金额和币种；
- 自建模板提供相同预填字段，并绑定读取时的 template revision；
- 模板不提供管理状态、当前起止日期、提醒、拼车、付款或私人备注，这些由调用请求明确填写或使用正式默认；
- 调用方可以覆盖模板建议字段，但确认卡必须标明模板原值与覆盖值；
- 模板建议金额缺失时必须由用户提供，不能伪造零元；
- 选择模板只生成提案，确认前不创建订阅、周期或付款；
- 模板图标按现有本地引用规则复用，不复制远端 URL；提案提交前模板变化或消失时返回冲突。

### 11.4 敏感字段边界

- 有效共享 token 在 `readOnly` 和 `full` 模式下使用同一读取 DTO，可读取规格明确列出的 `note`、`paymentNote`、成员昵称、账号标识和管理网址；不再按客户端 scope 裁剪字段。
- 付款列表和财务事实属于只读能力；全局模式只决定能否创建变更提案，不改变读取结果语义。
- 付款附件仅返回 `attachmentCount`，不返回内部引用、内容哈希或附件 ID。
- 永不返回图片二进制、绝对路径、沙盒路径、security-scoped bookmark、内部 artwork URL、缓存 key 或其他本机秘密。
- 原生审批卡保留完整预览；MCP 准备结果与 `periodic_get_operation` 使用相同的固定 DTO 边界，包括汇总行、变更摘要和前后明细。

### 11.5 坏数据

读取发现无法转换的持久化记录时：

- 不删除、修复或跳过后伪装为完整成功；
- 周期和付款列表返回有效记录，整项查询的坏记录数写入每页的 `invalidRecordCount`，大于 0 时设置 `incomplete: true`；全部损坏也不伪装成空历史。
- 周期拼车快照的周期 ID 和订阅 ID 都必须与周期记录一致。归属不符的周期计为坏记录，全库和单订阅查询使用同一规则。
- 单条目标无法转换时返回 `INVALID_STORED_RECORD`，与 `ENTITY_NOT_FOUND` 区分。
- 存在坏订阅时不触发通知重新核对。

## 12. 写提案与确认状态机

```text
preparing
    ├──→ awaitingUserConfirmation
    │          ├──→ executing → committed
    │          ├──→ rejected
    │          ├──→ expired
    │          └──→ conflicted
    ├──→ invalid
    ├──→ cancelled
    └──→ failed
```

### 12.1 提案结构

每个提案包含：

| 字段 | 说明 |
| --- | --- |
| `operationID` | 服务端随机 UUID |
| `clientID` / `clientName` | 发起客户端 |
| `toolName` | 精确工具名 |
| `kind` | 穷举 mutation 类型 |
| `datasetID` / `datasetRevision` | 准备时数据集基线 |
| `affectedIDs` | 实际目标 UUID |
| `expectedRevisions` | 生成提案时读取的版本 |
| `before` / `after` | 字段级结构化差异 |
| `cascadeImpact` | 删除、重关联、图片回收影响 |
| `warnings` | 重叠、重复、清空字段、敏感字段等 |
| `requestDigest` | 规范化请求摘要 |
| `idempotencyKey` | 可选客户端幂等键 |
| `expiresAt` | 默认 5 分钟 |
| `status` | 当前状态 |

提案保存在 App 内存 actor 中，不进入正式 SwiftData、备份或同步。App 重启时所有未完成提案失效；完成回执在内存保留 10 分钟供 MCP 查询。

### 12.2 准备阶段

准备阶段必须：

1. 重新读取目标记录；
2. 校验共享 token 仍有效、凭据代次未变化、当前全局模式和工具 allowlist；
3. 校验 dataset ID、expected revision 和父子关系；
4. 使用正式 Domain 规则解析金额、日期、提醒和拼车；
5. 生成 before/after 和级联预览；
6. 生成稳定 request digest；
7. 将提案送入原生待确认中心；
8. 返回 `awaitingUserConfirmation`，不写正式数据。

工具目录使用同一份 schema 校验请求，未知字段在展开更新前拒绝。同一共享凭据代次在保留期内原样重试同一个幂等键得到原提案或回执；用相同键提交不同参数会报错。

准备失败不创建半成品记录、图片、付款或变更事件。

### 12.3 原生确认

确认卡必须展示：

- 来源“本机 MCP”、工具名、目标实体、operation ID 和过期时间；
- 字段级 before/after；
- 删除级联、附件清理、通知变化和其他副作用；
- 重复、重叠、清空字段、汇率与资源风险警告。

原生审批中心在同一窗口展示全部待确认项，支持上一项/下一项、单项批准/拒绝、全部批准/拒绝。批准和拒绝只能由用户在 Periodic 原生界面触发；MCP 不接收确认原文，也不提供远程批准工具。

批量批准并发调度独立提案；每项执行前仍独立重新验证 dataset、revision、权限、关系和资源 token。冲突只影响对应项，批量回执逐项返回 `committed`、`conflicted`、`failed` 等真实状态。关闭原生审批窗口不自动批准，也不改变待确认状态。
- 同一个 operation 只有取得执行权的原生操作能写入终态；批量拒绝逐项返回实际状态和错误。
- 原生窗口固定点击目标，不把已处理的提案替换成下一条。批量操作保留快照中的每个 ID，已处理项仍返回状态和原因。服务结束接收并回收已进入的请求后，拒绝余下待确认项。

### 12.4 执行阶段

用户点击确认后由 Periodic 立即执行，不等待模型再次调用：

1. 重新加载全局访问模式、目标对象和 dataset ID；
2. 重新计算 request digest 和影响预览；
3. 检查所有 expected revision；
4. 检查维护锁、导入和恢复状态；
5. 通过正式领域 Service 在一个事务提交；
6. 完成图片/附件提交或补偿；
7. 递增数据版本并核对通知；
8. 生成真实回执并更新操作状态。

任何条件变化都将状态置为 `conflicted` 或 `expired`，不能沿用旧确认强制执行。
- 审批时对比原始预览；分类删除还在写事务中核对受影响模板和内置覆盖的标识及 revision，数量相同但对象变化也必须重新确认。
- 显式指定的数据集 revision 在写事务中再次比较。执行中的提案持有重启保护直到记录终态；重建同一内置分类覆盖时分配新的 revision。续费确认区分周期报价与实付、付款日期及备注，省略付款日期时以准备日为准。未指定实付时，拼车车主按续费周期对应的订阅总价入账，其他订阅按本期报价入账。明确指定的实付金额优先，包括零元。

### 12.5 MCP 获取结果

`periodic_get_operation` 返回：

- `awaitingUserConfirmation`：尚未处理；
- `committed`：真实 entity IDs、new revisions、mutation ID 和清理状态；
- `rejected` / `expired` / `conflicted`：稳定原因码；
- `failed`：已回滚的用户可恢复错误；
- `unknown`：回执已过保留期或不属于当前共享凭据代次。

同一凭据代次下的所有本机 agent 可以读取该代次创建的 operation；重新生成、撤销或到期后不能读取或执行旧代次的等待中提案。

## 13. 各实体写入语义

### 13.1 订阅创建

必填：名称、计费类型、金额、币种、分类。支持 recurring 和 lifetime；周期型必须提供合法 1/3/6/12 月周期，到期日可空；终生型强制清空 expiry、cycleMonths、reminder 和 automaticallyRenews。

可选复合内容：

- 完整当前起止日期形成 initial 周期；
- `initialPayment` 提供实际付款：`paymentDate`、十进制字符串 `amount`、`currency`、可选 `note`，需同时拥有 `payments.propose`。可用 `recordInitialPayment` 显式声明，声明必须与是否提供付款对象一致。仅提供报价不会创建付款；有 initial 周期时自动关联它并保存覆盖日期，未生成周期时首次付款不带关联或覆盖日期。
- 拼车当前配置；
- 图标动作 `preserve`、`remove`、`chooseLocal` 或 `appleSelectionToken`。

订阅、initial 周期、拼车快照和首次付款必须同事务提交。任一步失败全部回滚。

从模板创建复用相同事务，只是先从模板生成预填输入；模板字段复制后即成为新订阅自身事实，之后模板修改不影响订阅。

### 13.2 订阅更新

- 必须提供 subscription ID 和 expected revision。
- 普通 patch 只修改明确字段，包括服务分类、计费类型、日期、金额、提醒和拼车配置。
- reminder patch 明确包含 `enabled`、规范化后的 `advanceDays` 和 `minuteOfDay`；周期型才适用，终生型固定关闭。自动续费开启时沿用正式规则使用到期日当天提醒；系统通知权限不由 MCP 修改。
- 计费类型变化必须展示自动清空和生命周期影响。
- 当前周期字段变化必须显式选择 `currentOnly` 或 `appendPeriodRecord`；日期不完整时禁止追加周期日志。
- 更新不生成付款；选择追加周期日志也只创建报价日志，不伪造实际付款。
- 停用/恢复使用专用工具，不通过自由 patch 混入其他变化。

### 13.3 订阅删除

- 支持 1 至 100 个目标，每个目标携带 expected revision。
- 预览至少包含订阅、周期、付款、付款附件、拼车记录和图标候选数量。
- 执行前重新计算数量和 revisions；不一致即冲突。
- 数据库事务成功后按正式引用规则清理资源，失败进入可重试清理队列，不回滚已经成功提交的数据库事务。
- 成功后取消相关通知并刷新全部窗口和菜单栏。

### 13.4 周期日志

- 周期日志是 `SubscriptionPeriodRecord` 的用户可见名称，表达使用/覆盖区间和当期报价，不等同技术日志、付款记录或审计事件。
- 新增 source 固定为 manual。相连的周期会在同一事务扩展连续订阅有效期，确认卡显示新的起止日。initial 和 renewal 只能由订阅创建或正式续费生成。
- start 必填，end 必须符合计费类型和日期规则；终生记录沿用正式历史规则。
- 允许重叠但必须在确认卡明确警告；疑似完全重复同样警告，不自动合并。
- 更新可修改选中日志的日期、类型、可空报价、币种、备注和拼车快照，不改变当前订阅设置或付款快照。
- 删除显示关联付款数量，解除付款的 `periodRecordID`，保留付款自身金额、币种和覆盖日期。
- `periodic_prepare_create_period` 可通过 `payment` 提供与 `initialPayment` 相同结构的实际付款，需 `payments.propose`。付款固定为 manual，自动关联本次创建的周期并记录覆盖日期；周期、付款及父订阅 revision 在同一事务更新。

### 13.5 付款

- 普通新增 kind 固定为 manual。
- payment date 不得晚于今天，金额非负。
- 关联周期必须属于同一订阅。
- 覆盖开始和结束必须同时为空或同时存在，且 start ≤ end。
- 更新付款不能改 subscription ID、kind、createdAt。
- 删除付款不修改当前订阅日期，不删除周期。
- 附件变更必须保留顺序、去重、租约和失败补偿。

### 13.6 模板

- 只能创建、修改和删除 user template。
- 名称去除首尾空白后非空；aliases 规范化、去空、去重。
- 模板只能保存建议计费、建议金额、币种、分类和图标，不保存订阅日期、状态、提醒、付款或备注。
- 更新和删除要求 template revision。
- 删除模板不修改已经创建的订阅。

### 13.7 分类与内置模板覆盖

- 分类名称去除首尾空白后非空，按现有规范化规则唯一。
- 删除分类时，自建模板与内置覆盖回到内置“其他”；不删除模板。
- 内置模板 key 必须来自当前离线 catalog；客户端不能构造不存在的 key。
- reset 只删除本地分类覆盖，不删除内置模板。

## 14. 图标与付款附件

### 14.1 读取

MCP 最多读取资源元数据，不返回图片内容和路径。资源 ID 是不透明业务 ID，不能直接等同内部内容哈希或缓存 key。

### 14.2 写入

首版不接受 base64 图片、任意客户端路径或调用方提供的 URL。MCP 提案通过穷举图标动作表达：

- `preserve`：保留现有图标；
- `remove`：移除自定义图标并回退稳定 SF Symbol；
- `chooseLocal`：要求用户在 Periodic 原生确认界面选择本地 PNG/JPEG；
- `appleSelectionToken`：使用 `periodic_search_apple_icons` 返回的候选 token；
- 付款附件可以重排或移除已有引用，新附件仍由用户在原生界面选择。

Apple 图标流程只在用户明确要求且全局模式为 `full` 时运行。搜索参数只接受非空 term、`cn/us/jp/hk` country 和 1...30 limit，调用现有 Apple Search API。结果返回名称、开发者和预览所需的候选信息，但持久化提案只保存服务端签发、绑定共享凭据代次 ID/候选 artwork URL/过期时间的 5 分钟 `appleSelectionToken`；调用方不能提交任意 URL。用户确认时 App 重新验证 token，只允许 `mzstatic.com` HTTPS 内容，经 MIME、大小和图片解码校验后保存为本地图标引用。

如果提案要求本地图片，确认卡在用户完成系统文件选择前不能执行。文件选择使用现有 App Sandbox 入口和 security-scoped resource；取消选择不会写入正式数据。Apple 图标下载失败同样保留提案可重试或允许用户改选，不写入数据库。

图片先经过格式、可解码性和大小校验，再取得草稿租约。数据库提交成功后保留实际引用；拒绝、过期、冲突或失败时释放并清理本次未提交资源。MCP 永远不能引用另一数据库或另一凭据代次猜测出的内部资源 key。

## 15. 并发、幂等与事务

### 15.1 Revision

- Subscription、Payment、user Template、custom Category 继续使用独立 revision；付款修改同时校验 payment revision 与父订阅 revision，不能只比较客户端回传的完整 DTO。
- MCP 实现前必须让 `SubscriptionPeriodRecord` 与核心需求对齐：本期报价允许未知而不是伪造为零，增加 note、独立 revision 和 updatedAt，并让 DTO 与 mutation input 携带这些事实；不能长期依赖 DTO 全值比较模拟版本。
- MCP 实现前必须为内置模板分类覆盖增加 revision；其现有 updatedAt 保留。assign 和 reset 都使用 compare-and-set，不能无条件覆盖。
- 父订阅的历史变化继续递增 subscription revision，确保详情旧草稿整体失效。

这些变更需要新的 SwiftData schema 版本和安全迁移；迁移失败保留原数据库，不清库、不回退内存库。

### 15.2 Dataset revision

新增单调递增的 dataset revision，由所有正式业务 mutation 在同一数据库事务更新。它用于：

- 列表游标失效；
- proposal 数据集基线；
- 多窗口和未来同步冲突判断；
- MCP 结果缓存失效。

只读操作、提案准备、拒绝和失败不递增 revision。

### 15.3 幂等

- prepare 工具接受可选 `idempotencyKey`，作用域为共享凭据代次 ID + tool name。
- 同一 key 和相同 request digest 在 10 分钟内返回同一 operation。
- 同一 key 配合不同参数返回 `IDEMPOTENCY_KEY_REUSED`。
- 正式提交使用服务端 mutation ID 作为幂等键；重试返回原回执，不重复创建实体、付款、周期或变更事件。

### 15.4 原子性

- 单实体普通更新为一个事务。
- 订阅 + initial 周期 + 首次付款为一个事务。
- 续费更新 + renewal 周期 +付款为一个事务。
- 周期 + 可选付款为一个事务。
- 批量状态变更和批量删除各为一个事务。
- 分类删除及全部回退关联为一个事务。
- 数据库事务中不得等待网络、用户确认或文件选择。

## 16. 写入后的副作用

统一领域 Service 必须在提交成功后完成或安排：

- `subscriptionDataVersion` 或 `templateDataVersion` 递增；
- 窗口、菜单栏和详情数据刷新；
- 订阅提交后的通知重新核对由 App 级服务从完整数据快照执行，无需主窗口保持打开；快照包含坏订阅时不撤销现有提醒。
- 停用、删除或日期变化后的通知撤销/重排；
- 图标与付款附件引用清理及失败重试；
- 未来 `MutationRecorder` 的 source=`mcp` 事件与 UndoEnvelope；
- MCP operation receipt 更新；
- 订阅资源更新通知（只有实现并声明 MCP resources capability 时）。

当前 UI 直接调用 Store 的路径需要逐步迁移到相同领域 Service。MCP 不得复制一套“写 Store 后手动补副作用”的平行实现。

## 17. 错误契约

工具业务错误使用 `isError: true`，正文同时包含机器可读结构和简短可读说明。协议格式错误使用 JSON-RPC 标准错误。

`tools/call` 可以省略 `arguments`，等同于传入空对象。显式传入 `null`、数组、字符串等非对象值时返回 HTTP 400 和 JSON-RPC `-32602`，不执行查询或写提案。

稳定业务错误码至少包括：

| 错误码 | 含义 |
| --- | --- |
| `AUTHENTICATION_REQUIRED` | 缺少或无效 token |
| `CREDENTIAL_EXPIRED` | 共享 token 连续 7 天未成功认证；HTTP 对外仍使用统一 401 challenge |
| `TOOL_NOT_ALLOWED` | 工具不属于当前服务能力 |
| `ACCESS_MODE_READ_ONLY` | 当前全局模式为只读版，写提案或有副作用工具被拒绝 |
| `ACCESS_MODE_DOWNGRADED` | 等待中的提案因全局模式降为只读版而失效 |
| `STORE_UNAVAILABLE` | 正式数据存储不可用 |
| `MAINTENANCE_LOCKED` | 导入、恢复、迁移等维护锁生效 |
| `ENTITY_NOT_FOUND` | 目标不存在 |
| `REVISION_CONFLICT` | 对象已变化 |
| `DATASET_CHANGED` | dataset ID 或 revision 已变化 |
| `INVALID_FIELD_VALUE` | 字段值违反 schema 或领域约束 |
| `INVALID_DATE` | 日期格式或日期关系无效 |
| `RENEWAL_NOT_DUE` | 已开启自动续费的周期订阅尚未达到续费确认日期 |
| `INVALID_MONEY` | 金额、币种、精度或溢出无效 |
| `RELATIONSHIP_INVALID` | 父子关系或周期关联无效 |
| `POSSIBLE_DUPLICATE` | 需要用户确认的重复警告，不直接写入 |
| `CURSOR_INVALID` | 游标无法验证或参数不匹配 |
| `CURSOR_STALE` | 数据变化导致游标失效 |
| `OPERATION_NOT_FOUND` | 操作不存在、不属于当前共享凭据代次或回执过期 |
| `OPERATION_EXPIRED` | 提案过期 |
| `OPERATION_REJECTED` | 用户拒绝 |
| `CONFIRMATION_UNAVAILABLE` | App 无法展示确认界面 |
| `PROPOSAL_QUEUE_FULL` | 待确认提案已达 100 条，处理待确认项或等待过期后重试 |
| `RATE_LIMITED` | 请求频率或并发超限 |
| `REQUEST_TOO_LARGE` | 请求超过大小限制 |
| `INTERNAL_ERROR` | 未分类内部失败，正式数据未部分提交 |

错误不得包含完整备注、付款明细、绝对路径、token、数据库 URL、底层 SQL 或 SwiftData 调试描述。

续费提案的 `expiry` 填写原到期日。使用中且有到期日的手动周期订阅可提前续费，自动续费项目未到确认日时返回 `RENEWAL_NOT_DUE`。不满足类型或管理状态条件时返回 `INVALID_FIELD_VALUE`。批准时重新校验版本、原到期日和预览的新周期，跨日导致日期变化时需要重新预览。准备失败不得创建待确认提案或修改业务数据。

## 18. 设置与原生界面

设置新增独立“MCP”页面：

- 总开关，默认关闭；启用时只启动本机服务，不自动生成 token；
- 全局访问模式分段控件：只读版 / 完整版，默认只读版；切换到完整版前说明写工具仍逐次原生确认；
- 当前监听地址和运行状态；地址可点击复制；
- 端口编辑与冲突错误；
- 共享凭据状态，显示未配置/有效/已过期、创建时间、最后使用时间和到期时间；
- “生成”“重新生成”“撤销”和一次性配置展示；原始 token 关闭后不能恢复；
- 明确说明所有本机 agent 共用该 token、七天未使用会过期，重新生成或撤销会立即断开现有客户端；
- 全局降为只读版前展示将失效的待确认提案数量，确认后立即降权；
- “打开待确认中心”；只读版且无历史回执时隐藏该入口；
- 最近失败的脱敏诊断；
- 明确说明 Periodic 必须运行，服务只在本机可用。

服务与共享访问凭据分组不常驻服务范围、共享凭据和七天滑动有效期的说明段落；生成凭据时保留一次性 token 展示与必要说明，重新生成和撤销仍需确认。

待确认中心：

- 按等待中、已执行、已拒绝、已过期分组；
- 等待中按创建时间排序；
- 卡片显示来源“本机 MCP”、工具、目标、字段差异、影响和警告；
- 只允许用户原生按钮确认或拒绝；
- 已提交回执可打开相关订阅或模板；
- App 激活时若有新提案，使用非破坏性提示；不强制抢占正在编辑的 sheet；
- 后台时可使用本地通知提示，但通知点击只打开待确认中心，通知动作不能直接批准。

## 19. 实现模块与依赖方向

建议目录：

```text
Periodic/
  Models/MCP/
    MCPAutomationDTO.swift
    MCPToolContracts.swift
    MCPError.swift
    MCPAccessPolicy.swift
  Services/MCP/
    MCPServerController.swift
    MCPAuthorizationService.swift
    MCPToolCatalog.swift
    MCPProtocolRouter.swift
    MCPMutationProposalService.swift
    MCPProposalRegistry.swift
  Services/Automation/
    PeriodicAutomationQueryService.swift
    SubscriptionMutationService.swift
    TemplateMutationService.swift
  Features/MCP/
    MCPApprovalCenter.swift
    MCPSettingsFeature.swift
  Views/Settings/
    MCPSettingsView.swift
  Views/MCP/
    MCPApprovalCenterView.swift
```

依赖保持：

```text
MCP Transport → MCP Router → Automation Service → Domain Service → Store/System Adapter
```

禁止 Store、Domain 或持久化实体反向依赖 MCP SDK、HTTP 类型或 JSON-RPC。

### 19.1 MCP SDK

实现采用 Foundation 与 Network，不引入额外 MCP SDK 或 HTTP 依赖。评审时官方 Swift SDK 尚未发布明确支持 MCP `2026-07-28` 且同时满足当前 macOS 26、Swift 6 严格并发与本机 listener 边界的稳定版本，因此没有固定到旧协议版本的 SDK。

当前协议适配层必须保持以下边界：

- 只绑定 loopback，使用固定 `/mcp` POST 端点；
- 显式实现 server/discover、tools/list、tools/call、通知 202、版本与能力校验；`2026-07-28` 不实现已移除的 initialize/initialized 握手；
- 在 MCP 路由前校验共享 Bearer token；未认证 `/mcp` 只返回普通 Bearer challenge，不提供 OAuth discovery、注册、浏览器授权或 token 兑换端点；
- JSON-RPC、HTTP 与 MCP DTO 只存在于 MCP 模块，不渗透 Domain、Store 或持久化实体；
- 保持独立协议 smoke test；以后切换官方 SDK 时不得改变工具名、权限、确认或数据响应契约；
- 不引入外部网络请求、遥测、SSE 常驻连接或第二个数据库所有者。

## 20. Schema 与现有代码改造

实现前置：

1. 把订阅、周期、付款、模板和分类的 UI 草稿校验下沉到 Domain/Service，View 只负责表单状态。
2. 建立统一 `SubscriptionMutationService`，封装 create/update/state/renew/delete、付款、周期、图片和通知副作用。
3. 建立统一 `TemplateMutationService`，封装模板、分类、覆盖和图标副作用。
4. 新增 period 可空报价、note、revision、updatedAt，以及 built-in assignment revision 的 schema 迁移；现有周期报价迁移为明确已知值，不丢失数据。
5. 调整付款更新和删除入口，显式使用 payment revision 与父订阅 revision，而不是依赖完整 DTO 相等。
6. 新增 dataset revision 的持久化事实和事务更新入口。
7. App UI 调用方迁移到统一 Service，证明 MCP 和 UI 使用相同写入路径。
8. 增加 `MutationSource.mcp`；变更记录功能尚未实现时先保留明确扩展点，不伪造审计成功。
9. 增加 MCP 设置、共享 token 摘要、七天滑动有效期与旧 OAuth 数据清理。
10. 最后接入 HTTP Server 和 MCP tool router。

不得先让 MCP 直接调用现有 Store，再把领域 Service、通知和资源清理留作后续。

## 21. 日志、隐私与审计

允许记录：

- request ID、operation ID；
- 共享凭据代次 ID 短前缀；
- tool name；
- 状态、耗时、结果数量、错误码；
- 是否请求/完成原生确认。

禁止记录：

- bearer token、Authorization header；
- 订阅或成员完整名称；
- 备注、付款备注、附件内容；
- 精确金额明细；
- 图片路径、数据库路径、请求完整 JSON；
- before/after 完整载荷。

未来变更记录启用后，MCP mutation 使用 source=`mcp`，origin 只保存共享凭据代次 ID、operation ID 和 tool name 的稳定引用，不保存 prompt、模型回复或 token。

## 22. 测试策略

项目约束禁止 UI 测试；使用单元、集成、协议 conformance、构建和手工界面验证。

### 22.1 Domain 与 DTO

- JSON Schema 与 Swift Codable 双向一致；
- unknown field、missing/null/value patch 语义；
- 金额精度、零值、负数、溢出和未知币种；
- 日期今天、月末、闰年、跨年和无效日期；
- recurring/lifetime 字段组合；
- 拼车角色、人数、币种、成员 UUID 和金额；
- DTO 不泄露内部路径或资源 key。

### 22.2 CRUD

每个实体至少覆盖：

- 新增成功与重复重试；
- 读取单条、筛选和分页；
- patch 保持、设置、清空；
- stale revision 冲突；
- 删除预览与执行前影响变化；
- 事务中途失败回滚；
- 成功回执包含真实 ID 和新 revision。

专项覆盖：

- 订阅创建同时生成 initial 周期和首次付款；
- 续费原子更新；
- 删除订阅级联及资源清理重试；
- 删除周期解除付款关联；
- 删除付款不改当前订阅；
- 删除分类回退模板和内置覆盖；
- 拼车当前配置与历史快照隔离；
- 附件顺序、去重、租约和取消无写入。
- 服务分类/计费类型/状态分组查询与总数一致；
- 提醒开关、提前天数、时间规范化及终生型强制关闭；
- 修改订阅时间时 `currentOnly` 与 `appendPeriodRecord` 的不同结果；
- 周期日志新增、读取、修改、删除、重叠警告、备注和可空报价；
- 从内置/自建模板新建、模板 revision 冲突和缺失建议金额；
- 本地图标取消无写入，Apple 搜索 token 过期/跨客户端/伪造 URL 拒绝，成功选择只保存本地引用；
- 首页状态桶总和、有效/过期口径、7/15/30 天临期和分币种预估；
- cachedOnly、identity、过期缓存、缺汇率和显式 refresh 的换算结果与披露；

### 22.3 鉴权与安全

- 服务默认关闭，只绑定 IPv4 loopback，远程 bind 请求拒绝；
- 未生成凭据时 `/mcp` 返回 401；缺失、错误、已撤销或已过期 token 返回相同 Bearer challenge；
- token 原文不进入持久化记录、日志、错误、通知、崩溃信息或自动剪贴板写入；
- Host、Origin 和 DNS rebinding 检查；
- 生成的摘要可在 App 重启后认证，原始 token 无法从持久化状态恢复；
- 新 token 初始有效 7 天，成功认证把到期时间滑动到当前时间加 7 天、立即持久化且不改变 token 值；失败认证、App 启动、打开设置和全局模式切换均不续期；
- App 在成功认证后立即重启仍保留最新到期时间，异常退出不能使已撤销、已过期或旧代次 token 恢复；
- 连续 7 天未使用后返回 401；过期 token 不能自行恢复，重新生成后旧 token 下一请求立即失效；
- 所有 agent 共用凭据代次、operation 可见范围、并发和速率配额，不按 agent 归因；
- 旧 OAuth registrations、clients 和待确认提案按迁移规则清理，旧 OAuth 路径返回 404；
- 服务全局模式默认只读版，工具列表随全局模式变化；
- 只读版 `tools/list` 不含任何 `periodic_prepare_*`、Apple 图标搜索或汇率刷新能力；直接调用返回 `ACCESS_MODE_READ_ONLY`；
- 只读版可以查询付款、周期日志、首页总览和缓存汇率，且任何调用都不改变 dataset revision、受管文件或正式数据；
- 完整版显示全部 CRUD 提案工具，但不显示远程批准/拒绝工具，每次写入仍要求 Periodic 原生确认；
- full → readOnly 立即拒绝并终止等待中的未执行提案，已提交事务不被中断；readOnly → full 不恢复旧提案；
- 两种模式共用一个端点和共享 token，切换不重启服务、不更换 token、不迁移数据库；
- 请求体、响应体、并发和速率限制；
- 伪造 cursor、requestState、operation ID 和 revision 失败关闭；
- 凭据在提案确认期间撤销、过期或重新生成后，执行被拒绝。

### 22.4 协议与连接

- 标准 `initialize` / `notifications/initialized`、`tools/list`、`tools/call`，以及 `2026-07-28` `server/discover` 兼容路径；
- 首包无 `MCP-Protocol-Version` header、后续协商版本 header、协议版本冲突和不支持版本；
- JSON 与请求范围 SSE；
- Streamable HTTP disconnect cancellation；
- 普通 Bearer challenge、共享 token 配置和旧 OAuth 路径 404；
- 标准错误与业务错误区分；
- 官方 conformance suite；
- Claude、Cursor、Codex 各至少一个受支持版本的真实连接 smoke test，并验证新 agent 会话复用同一凭据时不出现授权页面。

### 22.5 并发与多窗口

- App UI 和 MCP 同时修改同一订阅，旧 proposal 冲突；
- 两个 MCP 客户端同时修改同一实体，最多一个成功；
- 提案等待期间删除目标；
- 数据集恢复或迁移使 proposal/cursor 失效；
- App 退出、更新重启和网络请求取消；
- 旧响应不能覆盖新窗口状态；
- 所有 Store 仍使用同一 `DatabaseSession` executor。

### 22.6 性能

- 10,000 条订阅下搜索和 cursor 分页；
- 付款与周期大历史分页；
- tools/list 稳定顺序与缓存；
- 并发上限不阻塞 UI；
- MCP 关闭时不启动 listener、不增加常驻查询或数据库工作。

## 23. 验收标准

| 编号 | 场景 | 通过条件 |
| --- | --- | --- |
| MCP-AC-01 | 默认安装 | MCP 关闭，无监听端口，无共享凭据 |
| MCP-AC-02 | 首次连接 | 用户在 Periodic 生成共享 token，并把地址和 Bearer token 配置到 MCP 管理器；无需 OAuth 或浏览器授权，App 退出后连接失败 |
| MCP-AC-03 | 未授权工具 | 不出现在 tools/list；直接调用也返回拒绝 |
| MCP-AC-04 | 查询订阅 | 分页、筛选、排序和 revision 正确，不泄露规格禁止字段 |
| MCP-AC-05 | 完整读取 | 订阅、周期、付款、模板、分类和覆盖均可按稳定 ID 读取 |
| MCP-AC-06 | 新建订阅 | 原生确认前无写入；确认后按规则生成订阅及可选历史/付款 |
| MCP-AC-07 | 修改订阅 | 显示字段差异；stale revision 不覆盖新数据 |
| MCP-AC-08 | 停用与恢复 | 使用正式状态命令，通知和预估同步变化 |
| MCP-AC-09 | 续费 | 当前设置、renewal 周期和付款同事务提交，重复重试不重复 |
| MCP-AC-10 | 周期日志 CRUD | 手动新增、纠正和删除符合重叠、备注、可空报价、关联付款和历史规则 |
| MCP-AC-11 | 付款 CRUD | 补录、纠正和删除不隐式修改订阅或周期日志 |
| MCP-AC-12 | 模板 CRUD | 只修改自建模板，不影响已创建订阅 |
| MCP-AC-13 | 分类 CRUD | 删除分类不删模板，全部关联回到“其他” |
| MCP-AC-14 | 内置分类覆盖 | 可读取、赋值和 reset，内置模板内容保持只读 |
| MCP-AC-15 | 订阅删除 | 确认展示真实级联影响；数据库原子删除，资源清理可重试 |
| MCP-AC-16 | 用户拒绝或提案过期 | 正式数据、图片和通知均不变化 |
| MCP-AC-17 | 确认期间数据变化 | 提案变为 conflicted，不强制执行 |
| MCP-AC-18 | Token 重新生成/撤销 | 旧 token 下一请求立即失效，旧凭据代次的待确认提案不能继续执行 |
| MCP-AC-19 | 网络边界 | 非 loopback、错误 Host、非法 Origin 和无 token 请求全部拒绝 |
| MCP-AC-20 | App 存储失败 | MCP 返回明确错误，现有数据保留，不切换内存库 |
| MCP-AC-21 | 客户端取消 | 未提交工作停止；已开始事务完成或回滚，不部分保存 |
| MCP-AC-22 | MCP 关闭 | 普通 App CRUD、通知、菜单栏和数据交换行为保持不变 |
| MCP-AC-23 | 分类与类型查询 | 可按服务分类、计费类型、状态、到期状态和币种筛选或分组，分组总数与全库一致 |
| MCP-AC-24 | 提醒设置 | 查询和修改开关、提前天数及时间；终生强制关闭，系统通知权限不被修改 |
| MCP-AC-25 | 修改订阅时间 | 明确选择仅更新当前设置或追加周期日志，后者不生成付款 |
| MCP-AC-26 | 图标选择 | 本地图片和 Apple 候选均经原生确认与校验，数据库只保存本地引用，任意 URL 被拒绝 |
| MCP-AC-27 | 从模板新建 | 内置和自建模板均可预填；金额缺失须补充，模板变化使旧提案冲突 |
| MCP-AC-28 | 首页总览 | 总数、有效周期、有效终生、过期、停用、未知日期和待续费与 App 首页口径一致 |
| MCP-AC-29 | 预估与换算 | 原币种月均/年化始终完整；近似换算包含基准币种、日期、来源和陈旧标记，缺汇率不返回部分合计 |
| MCP-AC-30 | 默认模式 | 新服务全局模式为只读版，写提案工具不出现在 tools/list |
| MCP-AC-31 | 只读版完整查询 | 可查询订阅、周期日志、付款、模板、临期、首页和缓存换算，dataset revision 与受管文件均不变化 |
| MCP-AC-32 | 完整版写入 | 开放的 CRUD 只生成提案；原生确认前无写入，确认后复用正式事务 |
| MCP-AC-33 | 全局模式 | 全局只读时直接调用写工具返回 `ACCESS_MODE_READ_ONLY` |
| MCP-AC-34 | 动态降权 | full 降为 readOnly 后工具列表立即收缩，等待提案以 `ACCESS_MODE_DOWNGRADED` 失效，共享 token 只能继续读取 |
| MCP-AC-35 | 动态升权 | readOnly 升为 full 后显示完整提案工具，但旧提案不恢复且仍需逐次原生确认 |
| MCP-AC-36 | 双模式单实现 | 模式切换不更换端点、共享 token、数据库或协议版本，查询结果契约保持一致 |
| MCP-AC-37 | 七天滑动有效期 | 生成后有效 7 天；每次成功认证续期 7 天且 token 值不变，连续 7 天未使用后必须重新生成 |
| MCP-AC-38 | 多 agent 复用 | 新 agent 会话复用同一 MCP 管理器配置即可连接，不出现授权页面；所有 agent 共享 operation、并发和速率边界 |
| MCP-AC-39 | OAuth 清理 | 旧 OAuth token、registrations 和 clients 失效，OAuth discovery、注册、授权和兑换路径均不可用 |

## 24. 实施阶段

### 阶段 A：领域写入收敛

- 下沉表单校验；
- 建立统一 mutation services；
- 迁移 UI 调用方；
- 补 revision、dataset revision 和回归测试。

完成标准：不接入 MCP 时，现有 App 行为不变，所有正式写入通过统一 Service。

### 阶段 B：提案与确认

- 实现 DTO、工具目录、权限、proposal registry 和 Approval Center；
- 先用进程内测试 transport 验证全部 CRUD；
- 完成幂等、冲突、资源和通知副作用。

完成标准：不开放网络也可通过集成测试走完 prepare → native approval simulation → commit。

### 阶段 C：共享凭据与本机 HTTP

- 实现 listener、共享 Bearer auth、Host/Origin、限流和取消；
- 增加设置页、token 摘要、七天滑动有效期和旧 OAuth 一次性清理；
- 移除 OAuth 路由、每客户端权限和 MCP 远程批准；
- 保留 `network.server` entitlement。

完成标准：协议定向测试、真实客户端 smoke test 和新 agent 会话复用验证通过。

### 阶段 D：发布与兼容

- 更新隐私说明、第三方许可证和发布文档；
- 提供 Claude、Cursor、Codex 配置示例；
- 验证签名、公证、沙盒、自动更新重启与旧数据库迁移；
- 明确支持的 MCP 客户端和协议版本。

## 25. 风险与取舍

| 风险 | 决策 |
| --- | --- |
| 独立进程直接打开 SwiftData 导致并发和沙盒问题 | 不采用；App 本体托管 MCP |
| 新增本地 HTTP server 扩大攻击面 | 默认关闭、loopback、共享高熵 token、Host/Origin 校验、限流 |
| 模型绕过确认 | MCP 只能准备提案；执行由原生 UI 按钮触发 |
| UI 与 MCP 两套业务规则漂移 | 先收敛统一 Domain Service，再接 MCP |
| SDK 协议版本落后 | 固定版本前做兼容门禁和 conformance，不虚报支持 |
| 工具过多影响模型选择 | 显式 CRUD 工具按权限隐藏，描述稳定；不使用复杂 generic union |
| 图片经 MCP 泄露或撑大上下文 | 不返回二进制/路径，不接受 base64；本地选择留在 App |
| 提案等待造成客户端超时 | prepare 立即返回 operation ID；状态通过独立工具查询 |
| App 必须运行 | 明确产品约束，换取唯一数据库所有者和原生确认 |
| 所有 agent 共用 token，无法按调用方归因 | 明确这是单机单用户能力边界；只记录共享凭据代次，写入始终要求原生确认 |
| token 泄露后可被本机其他进程使用 | token 只展示一次、服务端只存摘要、七天滑动到期、支持立即重新生成或撤销 |
| 当前周期缺少独立 revision | 实现前完成 schema 迁移，不用弱比较长期替代 |

## 26. 外部规范与调研依据

- [MCP Streamable HTTP 2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http)
- [MCP Tools](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)
- [MCP Resources](https://modelcontextprotocol.io/specification/2026-07-28/server/resources)
- [MCP Pagination](https://modelcontextprotocol.io/specification/2026-07-28/server/utilities/pagination)
- [MCP Multi Round-Trip Requests](https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/mrtr)
- [MCP Cancellation](https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/cancellation)
- [MCP Security Best Practices](https://modelcontextprotocol.io/specification/2026-07-28/basic/security_best_practices)
- [官方 MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk)
- [Apple App Sandbox network.server entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.server)
- [Apple CryptoKit SHA256](https://developer.apple.com/documentation/cryptokit/sha256)
- [DBX MCP Server](https://github.com/t8y2/dbx/tree/main/packages/mcp-server)
- [DBX HTTP bearer 与 token file 实现](https://github.com/t8y2/dbx/blob/main/crates/dbx-mcp/src/runtime.rs)
- [Calends MCP Bearer token 实现](https://github.com/imetn/calends/blob/main/worker/ai/mcp.ts)

DBX 与 Calends 的可借鉴点是本机/自托管 HTTP 使用固定 Bearer token、连接配置跨 agent 会话持久化、服务端只保存或加载受控凭据、每次请求重新校验权限以及失败关闭。Periodic 在此基础上采用单一共享 token、七天滑动有效期和原生写入确认，不复制 DBX 的任意 SQL、Full access 或独立进程直开业务数据库模式。

## 27. 实现落点

- `Services/MCP/`：Streamable HTTP、JSON-RPC 路由、静态工具目录、认证、限流、查询适配与两阶段写入协调。
- `Models/MCP/`：访问策略、协议值、游标、操作回执、错误码及对外 DTO。
- `Features/MCP/` 与 `Views/MCP/`：服务设置、共享凭据一次性展示/重置、待确认队列和原生确认窗口。
- `AppServices` 继续装配唯一业务 Store；MCP 只调用查询服务和正式写入事务，不持有第二个 `ModelContainer`。
- `AppSchemaV7` 为周期、付款、模板和分类增加独立 revision，迁移只补默认 revision，不改写业务字段；V2–V6 使用冻结的历史模型快照，后续字段变更不得改变既有 schema checksum。
- 金额输入使用十进制主单位字符串，对外 revision 使用十进制字符串；所有响应携带 `datasetID` 与 `datasetRevision`。
- 自动化验证覆盖工具权限/Schema、提案幂等与过期、共享 Bearer token HTTP 连接、七天滑动续期和旧 OAuth 清理，以及“确认前不写入、确认后提交”的创建订阅路径。

协议实现直接基于 Foundation 与 Network，未引入额外 Swift SDK 依赖；外部契约仍固定为本规格定义的 MCP 版本和 Streamable HTTP 端点。
