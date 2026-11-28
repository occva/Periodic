<div align="center">
  <img src="Periodic/Resources/Assets.xcassets/AppIcon.appiconset/appicon-128.png" width="96" height="96" alt="Periodic 图标">

# Periodic

**原生、离线优先的 macOS 订阅管理工具**

集中管理软件订阅、会员服务与终生购买，清楚看到何时到期、每月大约花多少，以及实际支付过什么。

macOS 26+ · Apple silicon · 简体中文 / English

</div>

## 适合谁

Periodic 面向希望手动管理订阅，又不想连接银行账户或把财务信息交给在线服务的个人用户。当前价格、使用周期与实际付款分开记录，费用预估不会覆盖付款历史。

- **提前看到续费节点**：集中查看临期、过期和待确认续费的项目。
- **看懂长期成本**：分别汇总不同币种的月均与年化预估。
- **保留真实历史**：调价或修改订阅资料不会改写既有付款记录。
- **快速整理大量项目**：通过搜索、筛选、排序、分组和模板完成日常维护。

## 界面预览

<table>
  <tr>
    <th width="50%">首页</th>
    <th width="50%">日历</th>
  </tr>
  <tr>
    <td><img src="docs/images/homepage.png" alt="Periodic 首页"></td>
    <td><img src="docs/images/calendar.png" alt="Periodic 日历"></td>
  </tr>
  <tr>
    <th>报告</th>
    <th>时间轴视图</th>
  </tr>
  <tr>
    <td><img src="docs/images/report.png" alt="Periodic 报告"></td>
    <td><img src="docs/images/timelineview.png" alt="Periodic 时间轴视图"></td>
  </tr>
  <tr>
    <th>表格视图</th>
    <th>模板管理</th>
  </tr>
  <tr>
    <td><img src="docs/images/tableview.png" alt="Periodic 表格视图"></td>
    <td><img src="docs/images/template.png" alt="Periodic 模板管理"></td>
  </tr>
</table>

## 核心能力

| 领域 | 你可以做什么 |
| --- | --- |
| 订阅管理 | 新建、编辑、复制、停用、恢复和删除项目；支持月度、季度、半年、年度与终生类型，也可记录多人拼车身份、人数和成员报价 |
| 到期与提醒 | 查看临期、过期和待确认续费项目，接收系统通知，并在确认续费后更新下一周期 |
| 费用与汇率 | 原币种金额始终分开保存和展示；需要总览时，可使用本地缓存的 Frankfurter 参考汇率显示基准币种约值，不改写订阅报价或付款历史 |
| 周期与付款 | 按年份查看使用周期和实际付款，补录或修正历史，并为付款记录添加本地截图附件 |
| 浏览方式 | 通过首页、日历、报告、到期/付款时间轴和可筛选表格查看同一份数据 |
| 模板与图标 | 使用内置服务模板，或建立自己的模板、分类与图标 |
| 菜单栏速览 | 在菜单栏查看临期项目和可选的预估金额，并快速打开主窗口或订阅详情 |
| 本机 MCP | 可选择启用默认关闭的本机 MCP 服务，通过客户端授权、只读模式和变更确认连接外部工具 |
| 备份与迁移 | 导出包含订阅历史、付款附件、自定义模板、分类、设置和本地图标的 `.periodicdata` 数据包；导入前先预览变化并选择冲突处理方式 |
| 个性化 | 跟随系统/浅色/深色外观，简体中文/English，常用货币、货币格式与时间轴默认范围 |

## 本地优先与隐私

Periodic 无需账号，订阅管理、统计、提醒和备份等核心功能无需联网。

- 订阅、付款历史、拼车配置、自定义模板、付款附件和图标均保存在本地。
- 不包含遥测或广告，不会读取银行账单，也不会代替用户发起付款或自动扣款。
- 搜索品牌图标时会访问 Apple Search API；首页、菜单栏或汇率设置需要参考汇率时会访问 Frankfurter；检查和下载更新时会访问 GitHub Releases。这些请求不会包含订阅名称、金额、备注或附件内容。
- 本机 MCP 服务默认关闭，只监听 `127.0.0.1`。首次连接需要在 Periodic 中确认，默认全局模式为只读；完整模式下的数据变更仍需经过权限检查和用户确认。
- 导入与导出通过系统文件选择器完成；`.periodicdata` 数据包未加密，请像保护账单一样妥善保管。
- 自动检查更新和自动下载安装默认关闭，Sparkle 系统信息收集也保持关闭。

当前版本不提供 iCloud 同步或内置 AI 助手。MCP 仅用于连接用户主动授权的本机外部客户端，不会自动启用云同步或第三方 AI 服务。

## 安装与运行

正式安装包通过 [GitHub Releases](https://github.com/occva/Periodic/releases/latest) 分发。下载不带 `-local` 后缀的 `Periodic-<版本号>.dmg`；正式包仅支持 Apple silicon（arm64），要求 macOS 26 或更新版本。

打开 DMG，将 Periodic 拖入旁边的 Applications（应用程序），再从“应用程序”启动并推出磁盘映像。安装窗口只有应用图标、目标文件夹和拖拽提示。

当前公开发行包使用临时代码签名，未经 Apple 公证。首次打开被系统阻止时，请先确认下载来自本仓库，并尝试在 Finder 中右键选择“打开”，或前往“系统设置 → 隐私与安全性”选择继续打开。

<details>
<summary>系统仍阻止打开时使用终端移除下载隔离标记</summary>

```bash
xattr -rd com.apple.quarantine /Applications/Periodic.app
```

如果提示权限不足，再使用 `sudo xattr -rd com.apple.quarantine /Applications/Periodic.app`。此操作只移除下载隔离标记，不会为应用增加 Developer ID 签名或公证；Periodic 和打包脚本都不会自动执行此命令。

</details>

Release 同时提供 `SHA256SUMS` 用于核对下载文件完整性。应用内更新还会验证 Sparkle 签名；该签名用于确认更新来源，不等同于 Apple Developer ID 签名或公证。

在 Periodic 菜单选择“检查更新…”可下载新版本，确认安装后自动重启。打开的编辑弹窗会延后重启，保存或取消并关闭后才继续。更新或替换应用会保留本地数据，建议先在“设置 > 数据”导出备份。

### 系统要求

- macOS 26.0 或更高版本
- 从源码构建时需要支持 macOS 26 SDK 的 Xcode

### 从源码运行

```bash
git clone https://github.com/occva/Periodic.git
cd Periodic
./script/build_and_run.sh
```

脚本会构建 Debug 版本并启动应用。若只想体验界面而不读写正式数据库，可运行：

```bash
./script/build_and_run.sh --sample-data
```

样本模式使用内存数据库，退出应用后数据自动丢弃。

也可以直接用 Xcode 打开 `Periodic.xcodeproj`，选择 `Periodic` scheme 后运行。

## 开发

Periodic 使用 Swift 6 严格并发检查，界面基于 SwiftUI、Swift Charts 和 macOS 26 Liquid Glass，持久化采用 SwiftData；系统通知由 UserNotifications 管理。应用运行在 App Sandbox 中，文件访问通过用户选择的系统入口完成。本机 MCP 服务默认关闭，Sparkle 2.10.0 是应用更新使用的唯一第三方依赖。

```bash
# 单元测试（默认跳过独立性能测试）
./script/test.sh unit

# 独立性能基线测试
./script/test.sh --performance

# Release 元数据测试
./script/test.sh --release

# 构建并确认 Debug 应用能够启动
./script/build_and_run.sh --verify

# 生成本地验证用 Release 应用与 DMG
./script/release.sh --local
```

项目禁止 UI 测试代码与 target，只通过单元测试、性能测试、构建检查和实际发布包校验验证。`--local` 产物仅用于本地检查，不是正式发布包。

更多工程说明：

- [产品需求](docs/requirement.md)
- [架构说明](docs/architecture.md)
- [实现设计](docs/implementation/)
- [扩展功能规格](docs/extensions/README.md)
- [版本管理与发布](docs/releases/README.md)

## 许可

本项目基于 [GNU General Public License v3.0](LICENSE) 发布。
