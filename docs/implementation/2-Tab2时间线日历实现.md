# 2. 时间轴视图实现

> 版本：1.3｜日期：2026-10-04｜状态：已实现并持续迭代。
> 产品依据：[需求文档](../requirement.md)。

本文完整定义时间线 Tab 的需求、功能、数据库字段、接口、布局算法、提醒及验收。共用订阅编辑和数据库基础见 [Tab1 表格总览](1-Tab1表格总览实现.md)，偏好设置和数据恢复入口见 [Tab3 统计仪表盘](3-Tab3统计仪表盘实现.md)。

## 1. 需求与模块边界

| 需求 | 功能 | 数据及接口 | 用户结果 |
| --- | --- | --- | --- |
| TIME-01～04 | 横向连续日期轴，一条订阅一行，今天线 | subscriptions → TimelineService.load | 直接看到当前周期的到期位置 |
| TIME-05～07 | 1 月 / 3 月 / 1 年 / 5 年、宽度适配、纵向滚动、定位 | TimelineViewport、TimelineLayout | 完整范围适配窗口，切换不丢失中心日期 |
| TIME-08～09 | 无日期列表、详情、编辑、续费 | 同一筛选快照；复用 Tab1 服务 | 未知日期不伪造位置，修改后自动刷新 |
| TIME-10～15 | 前后平移、临期卡片、终生列表、排序与视图偏好 | TimelinePreferences、TimelineSnapshot | 临期不受轴上年份限制，排序与折叠可恢复 |
| DETAIL-01～05、PERIOD-01～06 | 从事件进入共享详情、全量历史、手动周期 | SubscriptionService.detail + PeriodService | 和列表同一详情；主轴不展开历史付款/周期 |
| NAV-05、RULE-01～04 | 共享筛选、自然日状态 | WindowSession.filter、Clock、DateRules | 与表格一致，跨日自动更新 |
| NOTIFY-01～06 | 系统授权、单条到期本地提醒、核对和点击路由 | subscriptions；NotificationService | 系统授权下处理未来提醒，异常可见可重试 |
| UI-01～04、QA-01～04 | 原生布局、可访问性、滚动性能 | TimelineStore、LazyVStack、语义化控件 | 1,000 条订阅可用，不依赖网络 |

时间轴只展示每条周期订阅当前保存的到期事件；终生通过独立列表查看，不制造时间轴事件。不展开历史付款、不预测未来续费、不提供拖拽改期，也不写入系统日历。所有记录修改和模板新建调用 Tab1 共享服务。单条提醒计划在订阅编辑器配置，Settings 只管理系统权限和调度状态。

## 2. 功能与页面流程

### 2.1 页面结构

```text
工具栏左侧：前一范围/今天/后一范围｜范围下拉（1 月/3 月/6 月/1 年/3 年/5 年）｜多字段排序
工具栏右侧：到期时间轴/付款时间轴｜筛选｜新建下拉｜提醒与特殊项目｜搜索
辅助入口：无日期周期项目(n)｜终生(n)
日期头：年份、月份/周/日刻度（纵向固定，跟随水平位置）
内容区：网格 + 红色今天线 + 纵向虚拟订阅行
每一行：左范围提示 / 精确日期锚点及标签 / 右范围提示
状态区：结果数量、加载/错误状态；需要时提示提醒调度异常
临期区：未来 7/15/30 天（默认 15）｜卡片数量｜详情/续费/轴上定位
```

每行只有一个事件。事件采用参考图中的轻量横向标签，不绘制整块卡片、图标底板、阴影、描边或行分隔：品牌图标与相邻的细状态条共同承担日期锚点，名称、剩余天数、短比例条和必要状态文字直接排列在窗口默认画布上。靠近窗口边缘时标签可以围绕图标锚点换向展开，但不得移动真实日期坐标。事件行高与表格页保持接近的原生紧凑密度。未来项目使用绿色比例条，过期和停用项目回到次要灰色并由文字补充语义；红色只用于今天线和今天日期圆点。

今天以红线和“今天 YYYY/MM/DD”文字共同标识。网格装饰不单独暴露给 VoiceOver；事件以完整名称、到期日期、剩余天数和管理状态提供可访问标签。

### 2.2 查询、排序与无日期

- 绑定 Tab1 同窗口的 SharedSubscriptionFilter，包括名称、管理状态、到期状态、服务类型、计费类型、币种；所有维度语义与表格一致。
- 筛选后分为 datedRows（有日期 recurring）、undatedRows（无日期 recurring）和 lifetimeRows（终生）；每个 dated 记录独占一行。主轴支持按名称、到期时间、剩余时长、订阅时间、周期、备注、当前金额、月均、年化、服务类型、到期状态及管理状态排序，并独立选择升序或降序。同值继续按名称、UUID 稳定排列；排序只改变纵向阅读顺序，不改变真实日期横坐标。
- 时间范围只影响坐标视口，不把范围外订阅从结果中筛掉。范围外的每行保留方向按钮。
- 无日期数量受相同筛选影响。点击“无日期(n)”打开 Sheet 列表，显示名称、管理状态、类型、补充日期操作；不在时间轴零点或今天放虚构事件。
- 补充日期调用共享编辑，成功后从无日期集合移入对应时间轴行；保留当前中心，提供定位已修改条目的入口，不自动强制移动用户视口。
- “终生(n)”单独显示同一筛选下的终生记录，提供详情、编辑、补录付款、复制、停用/恢复、删除；没有续费或补充到期日快捷操作。需改为周期型时进入完整编辑并明确切换。

### 2.3 首次进入和浏览

首次进入默认五年，今天位于日期内容区中央。恢复同窗口有效 SceneStorage 时使用原中心与缩放；无有效状态时才使用默认值。新窗口可使用用户保存的视图默认偏好，首次安装默认仍为五年。

| 动作 | 行为 |
| --- | --- |
| 水平滚动 | 向过去/未来浏览；日期头、网格、事件共享一份 offset |
| 纵向滚动 | 只移动行，日期头固定；虚拟化不可见行 |
| 切换范围 | 保留当前中心日期，包括小数日偏移；重新计算 pxPerDay |
| 点击今天 | 将今天日序号定位到中央，保留当前缩放 |
| 前一/后一范围 | 中心按当前缩放平移 ±1/3/12/60 公历月，月末钳制并保留小数日偏移；边界禁用 |
| 点击左/右范围提示 | 把该条目的到期日定位到中央，保留其行及纵向位置 |
| 点击日期点或标签 | 打开共享详情并全量展示历史，可手动维护周期和付款、编辑当前资料及续费 |
| 键盘激活事件 | 与点击一致；方向提示有日期和方向的可访问说明 |
| 系统减少动态效果 | 定位直接更新或缩短动画，不用大幅缩放动画 |

默认不允许拖拽事件。日期位置本身是事实的映射，修改日期必须经过共享表单的校验和保存。

### 2.3.1 详情与时间轴的作用范围

事件、无日期列表、终生列表及临期卡片使用同一个 detail(subscriptionID) 路由。详情结构和接口以 Tab1 第 2.3.1～2.3.3、6.6 节为准；真正的服务请求类型为 SubscriptionDetailQuery，不另建日历专用详情。

详情历史始终全量展示，不接收主轴 centerDay 的年份。主轴默认五年、缩放和今天定位保持原设计。

返回详情时保持主轴中心、缩放、纵向位置、筛选及焦点。补录独立历史或纠正旧周期保留主轴到期日。新增相连周期、续费或编辑订阅改变主订阅到期日时刷新主轴到期锚点与通知。自动刷新保留 viewport，提供“定位新到期日”操作。

### 2.4 空态与错误

| 状态 | 表现 |
| --- | --- |
| 全库为空 | 提供新建与导入，保留范围工具栏 |
| 筛选后无任何结果 | 显示无匹配，提供清除筛选 |
| 有结果但全部是无日期周期型 | 时间区说明“这些订阅尚未填写到期日期”，突出无日期入口 |
| 仅终生或终生+未知周期型 | 显示“当前无可定位的到期日期”，分别列出终生/无日期入口，不称全部日期缺失 |
| 都在范围外 | 每行显示方向提示，今天和范围切换仍可操作，不显示成无记录 |
| 查询刷新失败 | 保留旧内容及视口，明确未刷新并提供重试 |
| 数据集恢复/清空中 | 维护遮罩，阻止新修改；成功后清除旧数据集选择和草稿 |

### 2.5 临期卡片及截图核对

截图中的“近 15 天即将到期”独立模块在本页保留，默认 N=15，可切 7/15/30。范围值放 WindowSession.dueHorizonDays，Tab3 共用范围值，但 Tab2 卡片取当前筛选结果、Tab3 取全库，分别标注“当前筛选”/“全库”。每条订阅的提醒计划独立保存，不能因切卡片范围而改变。

临期区整个标题行可收起和展开，标题持续显示当前匹配数量。展开状态使用应用偏好持久保存，重新启动或切换页面后恢复上次选择；收起不修改临期范围、筛选或结果集合。

卡片集合 = 已筛选 recurring + active + `0 ≤ D ≤ N`，按 expiry/name/UUID 稳定排序。它独立于时间轴 viewport：即使正在浏览 2020 年，未来 15 天卡片仍按今天计算。零条明确显示当前条件下无临期，不伪造内容；有多条使用横向滚动卡片或按窗口换行，并始终显示总数。

卡片包含图标、名称、实际到期日、D、准确标签，点击进入共享详情，操作提供续费及“在时间轴定位”。定位以该 ID 最新 expiry 为准，记录已改期/删除先刷新；定位不改搜索筛选。新建入口使用共享新建菜单，不能在卡片区直接插入一条无效空记录。

截图中的“本周/本月”仅作预警意图参考，统一用今天、7 天内、30 天内等滚动日标签；截图的“加载更多”通过虚拟化承载全部匹配条目，不能让未绘制行不计数。截图“在日历中管理”不扩展为系统日历集成。

## 3. 数据库与表设计

### 3.1 不新增时间线事实表

时间线是 subscriptions 当前事实的投影。remainingDays、expiryStatus、坐标、刻度、比例在内存计算，不建 timeline_events/每日状态表。subscription_periods 和 payments 的历史不参与主轴事件生成；只有共享详情查询它们，不能因为补录历史而多画一个主轴事件。

| 表 | 本模块读取字段 | 写入边界 |
| --- | --- | --- |
| subscriptions | id、name、symbolName、iconAsset、billingKindRaw、managementStateRaw、categoryRaw、periodStartDay、expiryDay、currencyCode、reminderEnabled、revision | 详情编辑/周期续费委托 Tab1；本页不直接写模型 |
| icon_assets | id、relativePath、sha256、尺寸 | 只读缩略图；维护由 IconService 完成 |
| app_settings | viewPreferencesData、revision | 只保存视图等应用偏好，不保存通知权限或单条提醒计划 |
| store_metadata | datasetID、storeRevision | 验证快照、通知任务是否过期 |
| mutation_receipts | 本页无需直接读取 | 共享编辑和设置写服务使用 |

关系沿用 Tab1：一条订阅可选一张图片，提醒直接依赖其 expiryDay，无需复制订阅名称和到期日到另一张提醒表。

### 3.2 字段与投影字典

| 字段 | 类型 / 来源 | 约束和用途 |
| --- | --- | --- |
| subscriptionID | UUID / subscriptions.id | 行、详情及通知路由稳定标识 |
| name | String | 标签；通知内容使用当前保存名称 |
| iconAssetID / symbolName | UUID? / String | 优先图片，加载失败使用符号 |
| managementState | active / inactive | 停用行弱化；仅 active 可调度 |
| billingKind | recurring / lifetime | 决定日期轴/无日期/终生三类集合；终生不调度 |
| periodStart | LocalDate? | 已知时计算剩余比例，未知不补默认值 |
| expiry | LocalDate? | recurring 有值进入 datedRows，nil 进入 undatedRows；lifetime 单列 |
| remainingDays | Int? / 派生 | expiry - today 的自然日数 |
| expiryStatus | ExpiryStatus / 派生 | 周期型六种标签，终生 perpetual；算法引用 Tab1 第 5 节 |
| remainingRatio | Decimal? / 派生 | 包含首尾日，clamp 0…1；缺起止则 nil |
| revision | Int64 | 详情编辑/续费使用最新版本 |
| centerDay | Double / 会话状态 | 公历日序号，可包含小数以支持平滑滚动；非业务日期 |
| zoom | TimelineZoom / 会话及视图默认偏好 | oneMonth / threeMonths / oneYear / fiveYears |
| selectedSubscriptionID | UUID? / 会话 | 记录消失后清理，不能复用旧选择写新数据集 |
| dueHorizonDays | Int / WindowSession | 7/15/30，默认 15，两个页面共享范围值 |
| timelineRange | TimelineRange / WindowSession | 新窗口从通用设置读取一次默认值；当前窗口后续独立切换，不被设置变更覆盖 |

Double 只用于屏幕坐标，数据库和日期业务仍使用整数自然日；不把浮点坐标反向当作真实到期日保存。

### 3.3 付款事件样式

时间轴页面提供“到期时间轴 / 付款时间轴”窗口内样式切换。到期样式保持每个订阅一行、按当前范围完整适配窗口；付款样式复用付款日历和报告的 `PaymentActivityFeature`，把实际付款与预计自动续费投影到一条以固定日宽为基础、必要时扩展事件间隔的可横向滚动日期轴，不从周期记录或当前报价伪造历史付款。

- 实际付款使用正常图标；预计自动续费使用降饱和、降低透明度的图标，并在提示中明确标记“预计”。
- 日期轴按真实自然日排列，首次打开时将今天定位到视口中央。范围从最早事件前保留 30 天到今天后 12 个月；预测数据继续由既有规则生成，预计不得进入实际付款金额或笔数。
- 每月 1 日在中轴上方用短刻度和次要文字标出年份与月份，跨年时略加粗。月初靠近今天或当天有付款时仍显示年月，事件日期数字保留在中轴下方。
- 图标不限制展示数量，也不按日折叠；付款时间轴由父页面显式占满“即将到期”栏之外的剩余高度，日期列从容器顶部对齐，中轴严格使用该容器高度的一半。每个有事件的日期形成一整列，相邻事件日期列的图标中心至少相距图标宽度加半个图标宽度；自然日距离不足时只扩展两列之间的日期轴间隔，不用跨日期层级掩盖横向重叠。同一日期内的事件按稳定顺序全部放在中轴同一侧，不因图标数量少而拆散；相邻事件日期列上下交替以平衡整体版面。同日不超过 8 个图标时使用大于图标高度的步长，不发生相互覆盖；超过 8 个后改用错开层叠收拢，单列自然高度超过中轴一侧可用高度时再进一步压缩步长，最外层图标仍不得越界。每个有事件的日期保留中轴空心圆点，并在圆点正下方仅显示自然日数字；数字使用背景遮罩，位于中轴下方的连接线不得穿过文字。今日不使用专属长线或“今天”胶囊，与普通事件日期保持相同结构，仅将正常短连接线适当加粗。鼠标悬停时只有图标向上浮起、适当放大并提升到列内最高层，同时显示订阅名称、币种代码金额和当前周期；同年周期显示 `MM.dd-MM.dd`，跨年周期显示 `yy.MM.dd-yy.MM.dd`。静态连接线、圆点和日期数字不移动；移出后使用弹性缓动平滑复位，Reduce Motion 下取消动画。每列仅绘制一根连接最近图标与中轴的短连接线。全部事件的日期列归属和层级在滚动前稳定计算，横向日期单元继续由 `LazyHStack` 懒创建，滚动不得改变、隐藏或重新分配既有事件。付款时间轴不显示“回到今天”准心按钮；提醒与特殊项目菜单位于右侧主操作区，并紧邻搜索按钮左侧。
- 搜索、服务类型、管理状态和计费类型筛选通过订阅 ID 同时作用于实际付款与预计事件。每个事件均可独立打开对应订阅详情。
- 付款样式不复用到期样式的范围缩放；基础日宽保留事件真实疏密，只在相邻事件可能横向重叠时扩展间隔，避免把多年付款压进窗口后无法辨认。
- 付款日历、付款报告和付款时间轴在同一窗口内共用一份 `PaymentActivityFeature`。付款快照以 datasetID、订阅数据版本和本地参考日为缓存键，同版本并发加载合并；报告按年份和首选币种使用有界缓存。付款时间轴在创建事件前裁剪 12 个月范围外的预测数据，并在后台按付款快照版本、订阅筛选和参考日生成有界缓存的布局；布局预先建立日期与事件 ID 索引。只有当前悬停图标报告位置，未悬停图标在横向滚动期间不持续写入视图状态；保存图标按引用复用已解码图片。


### 3.4 提醒字段

| 表字段 | 类型 / 默认 | 校验及语义 |
| --- | --- | --- |
| subscriptions.reminderEnabled | Bool / 周期 true、终生 false | 单条提醒意图；终生固定 false |
| subscriptions.reminderAdvanceDaysRaw | String / `"1"` | 每条订阅独立配置；当前界面只保存一个非负自然日偏移，读取时兼容旧的逗号列表 |
| subscriptions.reminderMinuteOfDay | Int / 540 | 每条订阅独立配置；0…1439，540 即本地 09:00 |

日期减去提前天数若越界，订阅提交或调度结果需给出具体错误，不 wrap 为另一日期。不把系统授权、pending 请求列表、已投递状态存进备份；每次从系统获取当前状态。

## 4. 日期坐标与布局算法

### 4.1 坐标定义

令可用日期区宽度为 W，当前中心自然日序号为 C，可见跨度为 S 个真实自然日，则：

```text
pixelsPerDay = W / S
x(day) = W / 2 + (day.dayNumber - C) * pixelsPerDay
leftDay = C - S / 2
rightDay = C + S / 2
```

同一条公式用于事件、今天线、网格和点击定位。不得把每个月都当 30 天，也不得按数组位置均匀排月份。

范围对应公历月数 M = 1、3、12、60。切换范围时捕获中心对应的整数 LocalDate，以其减去 floor(M/2) 月作为跨度测量起点 A，以 A 加 M 月得到 B；S = B-A 的实际自然日数，再将该跨度对称放到原中心 C 两边。这样“一月”按中心附近真实月长定标，而视口可从月中开始；年和五年自然包含闰日。

一次缩放后 S 固定，平移不持续改变比例；再次缩放才重新计算。窗口变宽时固定 C 和 S，重算 pixelsPerDay。靠近支持日期边界时限制可浏览范围并显示边界提示，不能将坐标溢出为无效日期。

### 4.2 刻度、网格和文本

| 范围 | 主要刻度 | 分组标签 | 密度处理 |
| --- | --- | --- | --- |
| 1 个月 | 每日 | 月 / 年 | 空间不足时只画部分日数字，日期位置不变 |
| 3 个月 | 每周（公历周一） | 月 / 年 | 周线按真实日期，每月边界单独显示 |
| 1 年 | 每月首日 | 年 | 月宽随实际天数变化 |
| 5 年 | 每月首日 | 年 | 保留月网格；文字按可用间距抽样，避免 60 个标签重叠 |

先枚举视口及少量预取范围中的真实刻度日期，再映射坐标，不通过重复累加固定像素宽生成月份。只渲染可见刻度，行网格复用背景绘制，不每行各建一份完整网格视图树。今天圆点独立使用日号，即使在 3/5 年视图中也不把月份数字误作当天日期。

事件锚点在 `0…W` 时显示点和向右标签；标签宽度受剩余空间限制并可截断，完整内容通过悬停、详情及 VoiceOver 获取。锚点越过左/右边界时改为边缘方向按钮；按钮用于定位，必须与真正事件点的视觉样式区分，不暗示到期日就在边缘。

### 4.3 滚动同步与虚拟化

时间轴不维护与日期中心分离的内容偏移。当前范围直接映射到内容区完整宽度，窗口缩放时保持中心日期和跨度不变并重新计算 `pixelsPerDay`；刻度文字根据可用间距抽样，网格与事件仍使用真实日期坐标。触控板横向滚动按当前 `pixelsPerDay` 换算为中心日期变化，顶部刻度、网格与事件使用同一个中心同步重建；纵向滚动事件继续交给订阅行列表。前一范围、今天、后一范围仍按完整跨度改变中心日期，不引入另一套水平滚动真值。

纵向使用 `LazyVStack`，采用紧凑的固定统一行高，按 subscriptionID 保持身份，使常见窗口高度能同时浏览更多服务。单行只持有一个事件视图；共享图片缓存按 assetID + 摘要缓存。筛选/数据变化才重建业务投影，像素滚动只做布局，不重新查询数据库或计算全库费用。

布局验证覆盖范围切换、窗口缩放、纵向滚动和键盘焦点。只有原生方案确实无法保持同步/可访问性时，才引入窄范围 AppKit 桥接；业务规则与坐标公式保持独立。

### 4.4 日期变化

App 级 ClockCoordinator 观察启动、前台激活、唤醒、系统日期/时区变化，并安排下一次本地午夜刷新。使用 Calendar 计算下一自然日边界，不能循环等待固定 86400 秒。休眠后先重新取 today，过期定时器不能补播多个旧事件。

跨日只刷新今天线、标签、比例、共享筛选结果与统计资格；保留用户当前中心。点击“今天”才将今天重新居中。提醒调度也订阅同一日期变化事件。

## 5. 时间线接口设计

沿用 Tab1 的 LocalDate、SubscriptionDTO、SharedSubscriptionFilter、SnapshotVersion、MutationContext 和错误定义。以下命名类型在表中定义字段，属于接口草案。

```swift
protocol TimelineService: Sendable {
    func load(_ query: TimelineQuery) async throws -> TimelineSnapshot
}
struct TimelineQuery: Sendable {
    let filter: SharedSubscriptionFilter
    let today: LocalDate
    let dueHorizonDays: Int
}
struct TimelineSnapshot: Sendable {
    let version: SnapshotVersion
    let asOfDay: LocalDate
    let totalCount: Int
    let matchedCount: Int
    let datedRows: [TimelineRow]
    let undatedRows: [UndatedRow]
    let lifetimeRows: [LifetimeRow]
    let upcomingRows: [TimelineRow]
}
```

| 类型 / 方法 | 输入或字段 | 返回与规则 |
| --- | --- | --- |
| TimelineRow | id、name、symbolName、iconAssetID?、managementState、periodStart?、expiry、remainingDays、expiryStatus、remainingRatio?、revision | expiry 非空；稳定日期顺序 |
| UndatedRow | id、name、symbolName、iconAssetID?、managementState、category、revision | 仅 recurring 且 expiry=nil；名称及 UUID 排序 |
| LifetimeRow | id、name、symbolName、iconAssetID?、managementState、category、revision | 仅 lifetime；无日期坐标，可进入共享详情 |
| upcomingRows | TimelineRow 数组 | datedRows 中 active 且 0≤D≤dueHorizonDays；不另查一个不同版本 |
| TimelineViewport | centerDay、zoom、spanDays、contentWidth | 窗口拥有，不进数据库；所选范围完整映射到当前内容宽度 |
| TimelineLayout.project | datedRows、viewport、today | LayoutSnapshot：ticks、todayX、rowPlacements |
| RowPlacement | subscriptionID、position | position = event(anchorX,labelMaxWidth) / before / after |
| TimelineLayout.zoom | viewport、newZoom | 中心不变的新 viewport |
| TimelineLayout.center | viewport、targetDate | 缩放不变，中心为目标日 |
| TimelineLayout.shiftRange | viewport、direction(previous/next) | 按当前 zoom 对中心作公历月平移，保持 zoom，支持日期边界检查 |

TimelineService.load 不接收像素尺寸或视口范围，因此不会错误排除范围外记录。布局为纯函数；`datedRows.count + undatedRows.count + lifetimeRows.count == matchedCount`，upcomingRows 是 datedRows 的子集，不能重复加到匹配总数。

TimelineStore 在 MainActor 持有 snapshot、viewport、loadState、requestGeneration。新筛选、相关 DataChange、today 或临期范围变化触发 load；窗口尺寸变化只重新布局。旧响应丢弃；详情调用 `SubscriptionService.detail`，传 subscriptionID、currentYear、共享 today，历史改动用 PeriodService，当前改动/续费用 SubscriptionService。两者事件语义区分，不另写第二套规则。

## 6. 本地提醒功能与接口

### 6.1 开关与授权流程

1. 提醒开关、下拉选择和自定义时间属于每条订阅；设置页不提供全局业务开关。
2. 普通启动、回前台和订阅保存只核对系统授权，不能间接弹出权限请求。
3. 用户在设置页明确点击“允许通知”时，notDetermined 才请求 alert/sound 授权。
4. 拒绝后设置显示“系统通知未允许”和打开系统设置指引，其他业务照常；授权恢复后前台核对重新安排。
5. 修改单条订阅的提醒选项或自定义时间随订阅一次保存，成功后核对请求；导入数据不能触发未经用户操作的授权弹窗。

### 6.2 计划生成

读取同一订阅快照并捕获一次 now / timeZone。候选记录须满足 recurring、active、expiry 非空、reminderEnabled=true 且系统允许通知。即使损坏/旧输入让终生记录带上日期，计划层仍拒绝调度并报告完整性错误。

订阅在下拉菜单中选择提前 1 天、3 天、7 天或自定义时间。预设选项使用本地 09:00；自定义时间换算为相对到期日的自然日偏移和当天分钟数，以便订阅改期后仍保持相同提醒习惯。目标自然日 = expiry - offset。未到时间构造公历日期组件的 `UNCalendarNotificationTrigger(repeats:false)`，时区为本次系统时区。若时刻 ≤ now 且本期到期日不早于今天，应立即补发一次；兼容数据中同一订阅有多个已错过时刻时，只补最近的一个。夏令时不存在的本地时刻采用 Calendar 的下一有效时刻，重复时刻取第一次；必须仍属目标自然日，否则跳过并在诊断中说明。

请求 ID：`subscription.<datasetID>.<subscriptionID>.<offsetDays>`。ID 不随名称/日期修改，修改后更新相同 ID 的内容和触发时间；新数据集使用新前缀，恢复后旧前缀全部移除。userInfo 仅包含 schemaVersion、datasetID、subscriptionID，不能依赖备份带回旧通知 ID。

通知文本包括当前名称、到期 `YYYY/MM/DD` 和目标通知日相对到期日的剩余天数。到期当天使用“今天到期”，不使用调度时刻的 D 作为数周后将显示的剩余天数。

### 6.3 核对、容量与竞态

`NotificationCoordinator` 为 App 级单实例，合并短时间多个变更，串行执行核对。触发原因：启动、回前台、时区/日期变化、订阅保存/改期/续费/停用/删除、单条提醒修改、恢复/清空以及用户点击重试。

核对流程：读取最新期望计划 → 查询本应用系统 pending/delivered → 删除已无资格、旧数据集或不再存在的请求 → 根据本机提交记录选出未提交的补发计划 → 新增/替换未来请求并立即提交补发请求 → 再读系统状态确认结果 → 发布状态。提交指纹包含请求 ID 和目标时刻，仅在本机保存，同一计划不因重启或用户清理通知中心而重复补发。变更若在调度期间发生，递增 generation，中途检查并停止旧计划，最后再以最新版本核对一次，避免旧请求覆盖新日期。

系统待发送容量不作为无限资源。实现一个可注入 capacityBudget，初始工程预算设为 64，用目标 macOS 环境验证；这不是操作系统保证，API 也不提供统一的最大值查询。按目标时刻、订阅 ID、offset 稳定排序，优先最近请求；实际添加错误与 pending 核对可能进一步降低可用数量。无法安排的候选数显示为 deferredCount 或 failedCount，启动/回前台后补齐。

数量定义：candidateCount 为资格及未来时刻过滤后的候选；scheduledCount 为已核对正确存在的候选；deferredCount 为因预算未尝试的候选；failedCount 为尝试后仍未正确登记的候选。满足 `candidateCount = scheduledCount + deferredCount + failedCount`；清理旧请求失败另计 stalePendingCount。应用退出后系统可处理已提交的请求，不承诺后台自动扩充队列。

已到触发时刻的请求不再作为未来 pending 候选，而是在本期尚未到期时进入去重后的补发候选；系统状态快照与 now 需要一起更新。数据库提交成功后调度失败，不回滚订阅或付款，展示重试入口。

### 6.4 调度接口和输出字段

```swift
protocol NotificationService: Sendable {
    func authorizationStatus() async -> NotificationAuthorization
    func requestAuthorizationFromUserAction() async throws -> NotificationAuthorization
    func reconcile(reason: ReconcileReason) async -> NotificationReport
    func statusUpdates() async -> AsyncStream<NotificationReport>
}
protocol NotificationPlanBuilder: Sendable {
    func build(_ input: NotificationPlanInput) throws -> NotificationPlan
}
```

| 类型 | 字段 |
| --- | --- |
| NotificationAuthorization | notDetermined / denied / authorized / limited；保留平台原始状态用于适配 |
| ReconcileReason | launch / foreground / dayChanged / timeZoneChanged / dataChanged / settingsChanged / datasetChanged / retry |
| NotificationPlanInput | version、包含各自提醒计划的订阅 DTO 列表、now、timeZoneIdentifier、authorization |
| NotificationPlan | version、generation、computedAt、timeZoneIdentifier、按时刻排序的 candidates |
| NotificationCandidate | requestID、subscriptionID、offsetDays、fireDate:Date、dateComponents、title、body、userInfo |
| NotificationReport | version、checkedAt、authorization、candidateCount、scheduledCount、deferredCount、failedCount、stalePendingCount、lastError? |
| NotificationRoutingPayload | schemaVersion:Int=1、datasetID:UUID、subscriptionID:UUID |

系统适配器封装 `UNUserNotificationCenter` 的权限、getPending、add、remove 调用，便于用 fake 验证拒绝授权、容量限制和添加失败。NotificationReport 为内存状态，不进入备份；启动后允许显示“正在核对”。

订阅提醒字段通过订阅写服务提交，通知服务不直接改数据库。UI 仅在用户明确点击授权动作时调用授权方法，不能由普通 reconcile 间接触发系统权限弹窗。

### 6.5 点击通知

通知 delegate 解析并校验 payload，转到 MainActor 路由。无主窗口时先创建主窗口，数据集未加载时暂存一条待处理路由；加载后检查 datasetID 和 subscriptionID。

存在当前记录则打开共享详情，不要求记录满足当前筛选；记录已删除或通知属于旧数据集时进入表格总览并提示记录不存在。点击旧通知不得自动创建记录、恢复过期数据或改变订阅日期。

## 7. 组件拆分与实现顺序

| 建议位置 | 组件职责 |
| --- | --- |
| Views/Timeline/TimelineView | 工具栏、加载状态、内容组合 |
| Views/Timeline/TimelineHeader、TimelineRowView、UndatedSubscriptionsView | 刻度、事件及无日期 Sheet |
| Views/Timeline/UpcomingCardsView、LifetimeSubscriptionsView | 7/15/30 天临期卡片、终生独立列表 |
| Stores/TimelineStore、Models/TimelineViewport | 快照请求、窗口滚动和缩放状态 |
| Services/Timeline/TimelineService、TimelineLayout | 读投影和纯坐标算法 |
| Services/Notifications/NotificationCoordinator、NotificationPlanBuilder | 串行核对与纯计划生成 |
| Services/Notifications/SystemNotificationClient、NotificationRouter | 系统 API 和点击转场 |
| Services/ClockCoordinator | 共享今天与日期变化事件 |
| Views/Settings/ReminderSettingsView | 独立设置窗口内的系统授权、调度状态与重试视图 |

实施顺序：

1. 接入 Tab1 的 LocalDate、DateRules、过滤器、快照和维护路由，验证有日期周期/无日期周期/终生三个集合互斥且完整。
2. 实现并测试坐标公式、真实日刻度、缩放中心及范围外分类，再搭日期头和行。
3. 完成当前宽度自适应、纵向虚拟化、今天和事件定位；核对窗口缩放时所选范围始终完整可见。
4. 加入无日期与终生列表、近 15 天卡片、范围平移、共享编辑与周期续费、跨日刷新及可访问性。
5. 实现提醒计划纯函数、系统适配器和设置授权流程，最后接入提交事件与恢复事件。
6. 用大量数据和模拟系统失败验收，再在真实 macOS 26 验证滚动和通知。

## 8. 验收与故障测试

| 场景 | 断言 | 需求 |
| --- | --- | --- |
| 参考布局 | 日期横轴，一订阅一行，只有当前到期事件，无纵向日期分组替代 | TIME-01～04 |
| 月长及闰年 | 1 月 31 日、2 月 28/29 日、3 月 1 日间距按自然日，头部和锚点共坐标 | AC-03、AC-13 |
| 四种范围 | 首次五年、今天居中；来回切换保留同中心，窗口缩放不改变中心 | AC-13 |
| 宽度自适应 | 1 个月到 5 年均完整适配当前窗口宽度，不需要水平滚动；纵向滚动不移动头部 | TIME-02、TIME-05 |
| 范围外事件 | 两侧方向正确，点击定位到精确到期日，不修改记录 | TIME-07 |
| 无日期 | 数量受相同筛选影响、天数未知、不安排提醒；补日期后进入时间轴 | AC-04 |
| 共享筛选 | Tab1 与 Tab2 匹配 ID 集合一致；表格金额排序不改变日历日期排序 | AC-12 |
| 跨日与时区 | today 和标签更新、原年月日不变、正在浏览的历史中心不被强拉回今天 | AC-02～03 |
| 默认与拒绝授权 | 首次不弹窗；主动开启才请求；拒绝不影响保存和续费 | AC-15 |
| 计划内容 | 默认提前 1 日 09:00；3 日、7 日及自定义日期时间换算正确；错过时刻且本期未到期时只补发一次；补发使用实际剩余天数 | NOTIFY-02～03 |
| 修改与竞争 | 改期、续费、停用、删除移除旧请求；快速连续修改最终只保留最新计划 | AC-15 |
| 通知容量/失败 | 最近优先、四项候选计数守恒、待补数和失败数可见，重试不重复付款 | NOTIFY-05～06 |
| 数据集恢复 | 旧数据集请求移除；新权限取本机状态；旧通知点击回总览 | BACKUP-05 |
| 可访问性 | 红线有文字、方向按钮可键盘激活、事件 VoiceOver 信息完整、减少动态效果生效 | AC-21 |
| 规模 | 1,000 行只渲染可见/预取内容；像素滚动不触发 DB 读取，无持续主线程卡顿 | AC-22 |
| 15 天临期 | 0/15 日包含、16 日排除；切 7/30 边界准确；浏览时间轴年份不影响卡片；筛选仍生效 | AC-25 |
| 终生集合 | 不入 dated/undated/临期/通知，单独 lifetime 计数，三集合之和等于结果数 | AC-26 |
| 类型切换 | 周期改终生后移除旧通知及日期行；改回周期无日期后进入 undated，不造提醒 | DATA-06、AC-26 |
| 共享详情 | 任一事件/列表/卡片可进入，布局与 Tab1 一致；关闭回原中心、行与筛选 | AC-30 |
| 全量历史 | 主轴浏览旧年时详情仍展示全部历史，不移动主轴、不改默认五年范围 | AC-32～33 |
| 历史和当前 | 补录旧周期不生成额外事件/提醒；编辑当前订阅或续费才刷新当前锚点和提醒 | AC-34 |

坐标和提醒计划使用固定 Clock 的单元测试；滚动同步、系统权限、后台投递条件和辅助功能需实机检查。自动化只能证明请求构造与调度结果，不能把 Focus、休眠或系统策略下的实际送达时间当作应用保证。
