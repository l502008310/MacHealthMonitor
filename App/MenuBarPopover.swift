import AppKit
import Foundation
import SwiftUI
import MonitorKit

// 菜单栏弹窗（任务 mh-v21，V2.1 Task 1；设计「菜单按钮单击切换约 400pt 自适应
// 高度原生临时 NSPopover，外点关闭、记忆标签」）。
// - 单一数据源：内容复用详情风格（SystemView／HardwareView），读同一 MonitorModel
//   快照，不持有硬件句柄、不新增采集循环（设计 §3、§3.1；切换不重复采集由
//   PanelTests testSingleDataSourceNoRecollectionOnTabSwitch 覆盖）；
// - 独立可见状态：弹窗显示／隐藏不改变 MonitorRuntime 入口可见档（不覆盖详情、
//   不新增调度档；PanelTests testPopoverToggleWiringAndVisibilityIndependence）；
// - 顶部机型芯片内存、设置／更多；底部刷新状态、悬浮窗、打开详情；「更多」保留
//   原菜单全部操作（摘要指标切换、暂停／继续监控、设置、退出）；
// - 紧凑分层、等宽数值、滚动适配（页签内含 ScrollView）、语义色支持深浅色；
// - 原生渲染（NSPopover transient、SwiftUI 承载、焦点与搜索输入实际行为）未经
//   无头环境验证（本机 CLT 无 Xcode）；接线与纯逻辑由 PanelTests 覆盖。
// UI-09（V1.2 范围纠正，D9 修订 2026-12-29；取代 UI-08／V1.1 紧凑列表路线）：
// - 系统状态页签恢复 V1.0 原样：SystemView 原样嵌入，内容与布局零改动；
// - 温度与风扇页签恢复 V1.0 展示内容：经 HardwareView 的弹窗呈现配置
//   （HardwarePresentation.popover）嵌入，展示元素与详情窗口一致（分组命名、
//   风扇双行、逐台 RPM、严重热状态提示；V1.3 D10①：风扇进度条恢复）；
//   仅排布调整：隐藏筛选控制行与温度条、移除分区间分隔线、收紧间距；
//   传感器行仅名称＋当前温度（V1.3 D10③；数值依据见 HardwarePresentation
//   与任务报告）；
// - 尺寸：宽 400 pt 不变、高 900 pt（V1.0 为 400×400；加高系用户授权 800–1200
//   的原反馈③，取 900；两页签共用单一尺寸来源 popoverContentSize）；
// - 头部（机型芯片内存、设置、更多菜单）与底部（刷新状态、悬浮窗开关、打开
//   详情）及其全部操作、页签记忆、单一数据源保持 V1.0 行为；不新增订阅、
//   定时器、网络或权限。
// UI-14（bug 修复，外点关闭）：用户反馈「鼠标点到其他地方的时候，弹窗没有消失」
// ——菜单栏弹窗在用户点击弹窗之外（点击其他应用）时不消失。设计语义始终为
// 「外点关闭」（V2.1 Task 1，.transient，与 V1.0 基线 f4d956e 逐字一致）；本版
// 增加显式兜底：应用失去激活（NSApplication.didResignActive，即用户点击了其他
// 应用／窗口）时，若弹窗正在显示则显式关闭；.transient 保留作双保险。兜底观察
// 者由 MenuPopoverController 注册一次（控制器长生命周期、唯一注册点，块仅捕获
// [weak self]），deinit 成对移除——show() 反复新建呈现器不累积观察者；应用内
// 交互（「更多」菜单、弹窗内按钮、详情窗、悬浮窗）不使应用失活，本路径不触发，
// 不新增全局／本地 mouse 监听等任何其他事件监听。未验证：NSApp deactivate 实际
// 触发路径无头环境无法实测，留运行态验收（记录在任务报告）。
// UI-15（bug 修复，外点关闭机制重做）：用户真实复测证伪 UI-14——点击菜单栏打开
// 弹窗后，点击其他地方（桌面／其他应用）弹窗不消失，再点图标才收起；且该场景下
// 应用不走「激活→失活」路径，didResignActive 兜底同样不触发。实证 .transient
// （V1.0 基线起）与 UI-14 activation 系兜底均不生效 → 本版新机制不依赖应用激活
// 状态、也不依赖弹窗窗 key 状态，改用鼠标事件监听兜底：
// - 全局监视器（left／right mouse down）：应用外任意点击（桌面／其他应用），
//   事件 window 为 nil → 直接调度关闭；
// - 本地监视器（left／right mouse down）：应用内点击；仅当事件窗口≠弹窗内容窗
//   （event.window 与 NSPopoverPresenter.contentWindow 内部接缝身份比较）时调度
//   关闭；弹窗窗内点击（页签、按钮、滚动）绝不关闭；本地监视器块必须原样返回
//   事件（不得吞事件，return 同步执行、不等决策）；
// - 菜单安全（硬约束）：「更多」SwiftUI Menu 的菜单弹出窗属本进程、会触发本地
//   监视器，不得在 NSMenu 跟踪期间关闭弹窗（孤儿菜单风险）。取舍：识别菜单窗
//   跳过（类名含「Menu」或 level 为 popUpMenu，尽力而为识别、无私有 API）＋关闭
//   调度经 DispatchQueue.main.async 延后到当前事件派发／跟踪周期之后（识别漏判
//   时延后关闭给菜单跟踪周期先完成的机会；「菜单项点击完成后弹窗再关」为任务
//   允许的行为）；
// - 与 toggle 竞态：状态栏图标点击可能同时触发「监视器调度关闭＋toggle 的
//   dismiss」；关闭调度捕获当时活跃呈现器，执行时再核「仍为当前活跃呈现器且仍
//   在显」才关闭——幂等、净效果关闭、不得重开；show() 每次新建 NSPopoverPresenter
//   （既有结构），调度后的任何新 show 使捕获的旧呈现器≠活跃呈现器，不会误关
//   刚显示的新弹窗；
// - 防泄漏：监视器注册在控制器层（单一实例，与 UI-14 观察者同层），init 唯一
//   注册点（仅生产路径：injectedPresenter == nil；无头测试注入路径不创建 AppKit
//   事件监视器，随「测试替身不创建 AppKit 对象」房屋约定）、deinit 成对移除；
//   块仅捕获 [weak self]；show() 反复新建呈现器不使监视器随之累积；
// - 保留：.transient 与 UI-14 didResignActive 观察者均保留（三保险）；toggle／
//   dismiss 公共语义、标签记忆、尺寸常量、状态机零改动；不新增订阅、定时器、
//   网络、权限；仅新增鼠标事件监听（不引入 windowDidResignKey 等其他事件监听）。
// 未验证：菜单窗实际类名／level、本地监视器与 NSMenu 跟踪的运行时序、状态栏
// 图标点击的监视器路径均无头环境无法实测（本机 CLT 无 Xcode、禁止启动应用）→
// 留运行态用户复测（记录在任务报告）。
// 新文件未登记进 MacHealthMonitor.xcodeproj（pbxproj 不在本任务白名单，与 3B／4A
// 先例一致，记录在任务报告）。
// UI-16（菜单栏弹窗系统状态紧凑面板；用户已确认 V1.0 方案 B）：系统状态页签内容
// 由 SystemView 原样嵌入改为 CompactSystemPanel 紧凑面板（App/System/CompactSystemPanel.swift，
// 已登记 pbxproj）：紧凑三段居中蓝色小标题、细分隔线、12 pt 行右对齐等宽数字、
// 5 pt 圆角细条、内存 9 pt 蓝红紫灰分段＋图例、CPU 橙蓝两组＋60 秒同图双线（紧凑
// 拓扑未核实回退总使用率单线）、GPU 绿青驱动报告口径＋按总物理内存归一化趋势；
// ScrollView 滚动兜底、尽量一屏自适应。头部（机型芯片内存、设置／更多）、页签与
// 标签记忆、底部（刷新状态、悬浮窗、打开详情）、温度页签（HardwareView .popover
// 零改动）、外点关闭机制（UI-15 三保险）、尺寸常量（popoverContentSize 单一来源）
// 与单一数据源（同一 MonitorModel 快照、不新增订阅／定时器／采集循环）全部零改动；
// 详情窗口 SystemView 零改动（cpu.group.* 旧指标语义零改动，紧凑面板用新稳定标识）。
// UI-17（菜单栏弹窗单页合并；用户已确认 V1.1 设计）：双标签合并为单页——
// - 去掉双标签分段控件与弹窗标签记忆 UI：MenuPopoverTab／PopoverTabMemory
//   删除，控制器 tab／selectTab 移除（不再嵌 HardwareView；.popover 呈现配置
//   本体保留——详情窗口与既有测试消费，弹窗不再使用）；
// - 单页结构：头部不变 → CompactSystemPanel 原样零改动 → 新增
//   CompactThermalPanel（App/System/CompactThermalPanel.swift，已登记 pbxproj：
//   「温度」分组＝居中蓝色小标题＋细分隔线、命名温度传感器左名称右数值
//   12 pt 等宽行、沿用现有命名分区顺序与 V1.6 未命名簇隐藏裁定 D13①、
//   悬停来源＋60 秒最高；「风扇」分组＝名称左、RPM min–max 右同款行，
//   TG Pro 2.103 口径三值，名称悬停沿用 D13④ 标注）→ 底部不变；
// - 零改动项：详情窗口（SystemView／HardwareView .detail）、悬浮窗、外点关闭
//   机制（UI-15 三保险）、采样
//   频率、CompactSystemPanel、尺寸常量（popoverContentSize 单一来源）、
//   toggle／dismiss 公共语义；
// - 数据零改动：只读同一 MonitorModel 每快照缓存（thermalZoneSections／
//   fanRows，O(1)），不新增采集／定时器／订阅／网络／权限。
// UI-17B（用户三条新裁定；任务 ui17b）：
// - 裁定①整页单一 ScrollView：CompactSystemPanel／CompactThermalPanel 内部
//   各自 ScrollView 移除（内容结构、行、分组不变；CompactSystemPanel 仅去
//   ScrollView 包装），本文件 MenuPopoverContent 外层以单一 ScrollView 包裹
//   头部→系统状态→风扇→温度→底部 全部内容；「尽量一屏」靠内容紧凑实现，
//   滚动兜底只有外层一个；
// - 裁定②分组顺序：系统状态→风扇→温度（风扇在温度前，见 CompactThermalPanel
//   body 的 fanSection→thermalSection）；
// - 裁定③诊断双写（临时手段，ui17f 已按集成候选要求全部清理：诊断站点与
//   诊断文件类型均删除，历史见任务报告）；
// - 零改动项：详情窗口（SystemView／HardwareView .detail）、悬浮窗、外点关闭
//   机制、采样频率、尺寸常量（popoverContentSize 单一来源）、toggle／dismiss
//   公共语义；CompactSystemPanel 仅去 ScrollView 包装（裁定①），其余零改动。
// UI-17C（孤儿窗修复；运行态诊断证据 tmp/ui16-diag.log；白名单仅本文件）：
// - 裁定①present() 移除应用激活与内容窗 key 化调用（V1.0「搜索框可输入」遗留，
//   现无弹窗搜索框；诊断证明二者之后系统约 14ms 自行关闭弹窗——resign 且
//   visible=false，为外点关闭失效/孤儿窗诱因）；
// - 裁定②scheduleDismissFromMonitor 执行守卫去 visible 要求（系统自行关闭后
//   孤儿窗清理不再被挡成 no-op），仅保留「捕获呈现器===活跃呈现器」身份守卫；
//   dismissPopover 无条件 close（未显示时安全 no-op）；
// - 裁定③show() 新建 NSPopoverPresenter 前先对旧 realPresenter 调 dismissPopover
//   （杜绝多弹窗/孤儿窗叠加）；
// - toggle／dismiss 语义、尺寸、内容、页签结构、详情／悬浮窗零改动。
// UI-17D（孤儿窗拆除修复；运行态诊断证据 tmp/ui16-diag.log；白名单仅本文件）：
// ui17c 移除两调用后 present 仍约 13ms 被系统关显示态（isShown 转 false 而窗口
// 仍可见＝孤儿窗）；dismissPopover 调 popover?.close() 时 isShown=false 为
// no-op，窗口不消失。
// - 裁定①present() show 后捕获内容窗（capturedWindow）；
// - 裁定②dismissPopover() 经纯函数 popoverTeardownAction 三分支决策：popover
//   仍在显→close；否则捕获窗仍可见→直关捕获窗（孤儿拆除）；皆无→no-op；
// - 裁定③show() 新建呈现器前先关旧呈现器（ui17c 既有）即会拆旧窗，保留；
// - toggle／dismiss 语义、尺寸、内容、页签、详情／悬浮窗／采样零改动。
// UI-17E（opening-click 误关修复；运行态诊断证据 tmp/ui16-diag.log 06:00:46–47；
// 白名单仅本文件）：打开弹窗的同一次鼠标事件经 global／local 监视器调度，Task
// 延后到 show 之后才执行，捕获的呈现器已是新呈现器，身份守卫放行，把刚开的窗口
// 关掉（弹窗闪现即灭）。
// - present() 主线程记录 lastPresentedAt＝systemUptime（单调秒；主线程单线程
//   读写——@MainActor 呈现器＋主队列 Task，无跨线程竞态）；
// - scheduleDismissFromMonitor 的 Task：「捕获呈现器===活跃呈现器」且
//   now−lastPresentedAt＜0.5s 时跳过（纯函数 popoverOpeningClickGraceSkips
//   决策）；宽限期外照旧 closePopover／closeCapturedWindow／
//   noOp；
// - 宽限期 0.5s 取舍：期间外点不关弹窗，宽限期后再次点击即照旧关闭（下一次
//   点击即关）；
// - 其余零改动。
// UI-17F（清理临时诊断，准备集成候选；白名单仅本文件与 PanelTests）：
// - 移除全部临时诊断代码：诊断输出与诊断文件写入的全部调用点、诊断文件类型
//   本身、present／toggle／grace-skip 等诊断记录行（含仅诊断用途的局部变量）；
//   本文件与测试文件不再含诊断标记；
// - 功能全部保留：popoverTeardownAction 窗口拆除、capturedWindow 捕获与孤儿
//   拆除、宽限期守卫（popoverOpeningClickGraceSkips）、show 先关旧呈现器、
//   单页布局、风扇→温度顺序等；
// - 历史诊断记录见任务报告（tmp/ui17-report.md ui17b–ui17f 节）与 git 历史。
// 未验证：单页布局（整页单一 ScrollView，内容高度自然堆叠）与悬停实际呈现
// 无头环境无法实测，留运行态验收（记录在任务报告）。
// UI-22（V22 运行态 bug 修复，人工已确认设计 2026-12-30；任务 ui22）：修复
// 「弹窗主界面／设置／打开详情／显示悬浮窗四按钮全部无效」——运行态文件日志
// （主代理插桩 tmp/ui-debug.log）证明：每次打开弹窗 NSPopover.isShown 在
// 200ms 内转 false（系统关闭显示态）、内容窗从未 key 化、按钮动作从未触发；
// 系统在 present 后约 13ms 即关显示态，留下「孤儿窗」——弹窗可见但其中
// SwiftUI 按钮收不到点击（UI-17D/E 曾记载同一现象）。既有全局／本地鼠标
// 监视器、didResignActive 兜底、opening-click 宽限期均正常工作，只是
// .transient 的「系统立即关窗」在旁干扰。
// - 裁定①present() popover.behavior 由 .transient 改 .applicationDefined——
//   .transient 把显示态维护交给系统，本应用场景下系统在 present 后即关显示态
//   （孤儿窗根因）；.applicationDefined 显示态由应用维护，系统不再自动关闭，
//   弹窗保持可点击、按钮动作正常触发；
// - 裁定②外点关闭完全由既有监视器承担：全局监视器（应用外点击，事件 window
//   为 nil）／本地监视器（事件 window≠弹窗内容窗；弹窗窗内点击绝不关闭）＋
//   UI-14 didResignActive 兜底——三者注册与触发经运行态诊断确认正常，移除
//   .transient 后其覆盖面不变；
// - .applicationDefined 下 dismiss 链逐分支确认（显示期间 isShown 保持 true）：
//   toggle 再点状态栏图标→isPopoverVisible=true→dismiss→closePopover；监视器
//   调度关闭→宽限期／身份守卫不变→closePopover（原 .transient 下 isShown 已
//   被系统置 false、close 成 no-op 而窗口残留，现正常关闭）；didResignActive→
//   isPopoverVisible=true→dismiss→closePopover；popoverTeardownAction 走
//   .closePopover 分支（孤儿拆除分支保留作防御路径，正常不可达）；opening-click
//   宽限期仍跳过打开点击的关闭调度（弹窗保持打开）；
// - 零改动：弹窗内容 MenuPopoverContent（全部按钮／头部／底部／更多菜单）、
//   toggle／dismiss 公共语义、尺寸常量、单一数据源、监视器注册机制、纯函数
//   （popoverTeardownAction／popoverOpeningClickGraceSkips／
//   popoverLocalEventSchedulesDismiss 签名与决策零改动）。
// 未验证：.applicationDefined 下按钮实际可点击性无头环境无法实测，留运行态
// 验收（主代理 GUI 验证，记录在任务报告）。

// MARK: - 弹窗尺寸（单一来源，D9 修订 V1.2）

/// 弹窗内容尺寸（D9 修订 V1.2 ④：宽 400 pt 不变、高 900 pt——V1.0 为 400×400；
/// 加高系用户授权 800–1200 的原反馈③，取 900；UI-17 单页合并后仍为单一尺寸
/// 来源）。单一来源：NSPopoverPresenter.contentSize 与 MenuPopoverContent
/// .contentSize 均引用本常量；PanelTests 断言两处一致。
let popoverContentSize = NSSize(width: 400, height: 900)

// MARK: - 弹窗呈现接缝（生产 NSPopover／测试记录器）

/// 弹窗呈现协议：生产用原生 NSPopover（.applicationDefined，外点关闭由鼠标
/// 监视器承担，UI-22）；测试注入记录器
/// （不创建 AppKit 对象，内容工厂不被调用，无头环境不触渲染）。
@MainActor
public protocol PopoverPresenting: AnyObject {
    /// 当前是否已显示。
    var isPopoverVisible: Bool { get }
    /// 显示弹窗：anchor 为锚点视图（生产恒传状态栏按钮）；内容经工厂惰性构建
    /// （仅真实呈现器调用）。
    func present(anchor: NSView?, contentView: @escaping @MainActor () -> AnyView)
    /// 隐藏弹窗。
    func dismissPopover()
}

/// 原生临时弹窗呈现器（生产）：NSPopover behavior .applicationDefined（UI-22；
/// 原 .transient——系统在 present 后即关显示态留孤儿窗，见文件头 UI-22）；
/// 外点关闭由 UI-15 鼠标监视器与 UI-14 didResignActive 兜底承担；内容经
/// NSHostingController 承载 SwiftUI。尺寸按 D9 修订 V1.2：宽 400 pt 不变、
/// 高 900 pt（内容内部滚动适配）；实际渲染、焦点与窗口 key 行为未经无头验证
/// （记录在任务报告）。
@MainActor
final class NSPopoverPresenter: PopoverPresenting {
    /// 弹窗尺寸（D9 修订 V1.2：400×900；与 MenuPopoverContent.contentSize
    /// 同源，均引用 popoverContentSize）。
    static let contentSize = popoverContentSize

    /// opening-click 宽限期（秒；UI-17E）。取舍：打开弹窗的同一次鼠标事件其
    /// 关闭 Task 延后到 show 之后才执行、会误关新弹窗（运行态诊断实测约 19ms）；
    /// 0.5s 充分覆盖该延迟。期间外点不关弹窗；宽限期后用户再次点击即照旧关闭
    /// （下一次点击即关）。
    static let openingClickGraceSeconds = 0.5

    private var popover: NSPopover?

    /// present 时捕获的内容窗（UI-17D）：孤儿窗拆除依据——系统自行关闭显示态
    /// （isShown=false）后 popover?.close() 为 no-op 而窗口残留，此引用仍可直接
    /// 关窗（裁定②）。未调用过 present 时为 nil。
    private var capturedWindow: NSWindow?

    /// 最近一次 present 时刻（systemUptime 单调秒；UI-17E）：opening-click
    /// 误关宽限决策依据（scheduleDismissFromMonitor 的 Task 消费）。主线程
    /// 单线程读写（@MainActor＋主队列 Task，无跨线程竞态）；未调用过 present
    /// 时为 nil。
    var lastPresentedAt: Double?

    var isPopoverVisible: Bool { popover?.isShown ?? false }

    /// 弹窗内容窗（UI-15 内部接缝：具体类属性，不改 PopoverPresenting 协议——
    /// 测试记录器不受波及）：本地监视器据此做「事件窗口===弹窗内容窗」身份比较
    /// （弹窗窗内点击绝不关闭）。未显示／无锚点时为 nil。
    var contentWindow: NSWindow? {
        popover?.contentViewController?.view.window
    }

    func present(anchor: NSView?, contentView: @escaping @MainActor () -> AnyView) {
        // 生产恒传状态栏按钮；无锚点即无呈现位置，不猜位置。
        guard let anchor else { return }
        let popover = popover ?? {
            let popover = NSPopover()
            // UI-22（裁定①）：.applicationDefined——原 .transient 下系统在
            // present 后约 13ms 即关显示态（isShown 转 false 而窗口仍可见＝
            // 孤儿窗，其中 SwiftUI 按钮收不到点击；运行态证据 tmp/ui-debug.log，
            // 见文件头 UI-22）；.applicationDefined 显示态由应用维护、系统不再
            // 自动关闭，外点关闭由 UI-15 监视器与 UI-14 兜底承担。
            popover.behavior = .applicationDefined
            popover.contentSize = Self.contentSize
            return popover
        }()
        // H1 修复（审查 review22）：把创建／复用的 NSPopover 写回属性
        // self.popover——原实现只存同名局部变量、属性恒 nil，致 isPopoverVisible／
        // contentWindow 恒 false／nil、dismissPopover 的 .closePopover 分支不可达
        // （.applicationDefined 下真实关闭链失效）。写回先例：下方 capturedWindow
        // 赋值（UI-17D）。
        self.popover = popover
        popover.contentViewController = NSHostingController(rootView: contentView())
        // UI-17C（裁定①）：移除应用激活与内容窗 key 化调用——V1.0「使搜索框
        // 可输入」目的遗留（弹窗模式无搜索框，不再需要）；运行态诊断
        // （tmp/ui16-diag.log）：二者之后系统约 14ms 自行关闭弹窗（resign 且
        // visible=false），为外点关闭失效/孤儿窗诱因。不再需要，移除。
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        // UI-17D（裁定①）：show 后捕获内容窗——孤儿窗拆除依据（见 capturedWindow
        // 属性注释；运行态诊断 tmp/ui16-diag.log：ui17c 移除两调用后 present 仍
        // 约 13ms 被系统关显示态，isShown 转 false 而窗口仍可见）。
        capturedWindow = popover.contentViewController?.view.window
        // UI-17E：记录 present 时刻（systemUptime 单调秒；主线程单线程读写）——
        // opening-click 误关宽限决策（scheduleDismissFromMonitor 的 Task 消费，
        // 见 popoverOpeningClickGraceSkips 与 openingClickGraceSeconds）。
        lastPresentedAt = ProcessInfo.processInfo.systemUptime
    }

    func dismissPopover() {
        // UI-17D（裁定②）：窗口拆除决策（纯函数 popoverTeardownAction，可测试）——
        // popover 仍在显→close popover（正常关闭优先）；否则捕获窗仍可见→直关
        // 捕获窗（孤儿窗拆除；运行态诊断：系统自行关闭显示态后 isShown=false，
        // popover?.close() 为 no-op、窗口不消失）；皆无→no-op（幂等）。
        // UI-22 注：.applicationDefined 下系统不再自行关闭显示态，常规路径恒走
        // .closePopover 分支；孤儿拆除分支保留作防御路径（正常不可达）。
        let action = popoverTeardownAction(popoverShown: popover?.isShown == true,
                                           capturedWindowVisible: capturedWindow?.isVisible == true)
        switch action {
        case .closePopover:
            popover?.close()
        case .closeCapturedWindow:
            capturedWindow?.close()
        case .noOp:
            break
        }
    }
}

// MARK: - UI-15 本地监视器关闭决策（纯函数，可测试）

/// UI-15 菜单安全：菜单窗识别（尽力而为，无私有 API）。「更多」SwiftUI Menu 的
/// 菜单弹出窗属本进程、会触发本地监视器；不得在 NSMenu 跟踪期间关闭弹窗（孤儿
/// 菜单风险）→ 菜单窗事件不调度关闭。识别信号（任一命中即视为菜单窗）：
/// ① 类名含「Menu」——AppKit 菜单窗为 _NSPopupMenu 等私有类；类名只读反射
///    （NSStringFromClass）不构成私有 API 调用；本库自有窗口类名（FloatingNSPanel、
///    NSWindow、NSPanel 等）均不含「Menu」；
/// ② 窗口级别为 popUpMenu（NSWindow.Level.popUpMenu，公开 API）。
/// 误判为菜单窗（假阳性）→ 少关一次（toggle 仍可关闭，无害）；漏判（假阴性）→
/// 延后关闭可能在跟踪期执行（残余风险；菜单窗实际类名／level 无头环境无法实测，
/// 留运行态复测观察）。
func popoverEventWindowLooksLikeMenuWindow(_ window: NSWindow?) -> Bool {
    guard let window else { return false }
    if NSStringFromClass(type(of: window)).contains("Menu") { return true }
    return window.level == .popUpMenu
}

/// UI-15：本地监视器事件是否应调度关闭弹窗（纯决策，可测试）。
/// - 事件窗与弹窗内容窗为同一窗（弹窗窗内点击：页签、按钮、滚动）→ 不调度
///   （硬约束：弹窗窗内点击绝不关闭）；
/// - 菜单窗（菜单安全硬约束：NSMenu 跟踪期间不得关闭）→ 不调度；
/// - 其余（本应用其他窗口——详情窗／悬浮窗／设置窗等）→ 调度（延后执行经
///   scheduleDismissFromMonitor，执行时幂等再核）。
/// eventWindow 为 nil（本地监视器罕见情形，如状态栏图标点击路径）→ 视为「弹窗
/// 外」→ 调度；执行时呈现器身份守卫兜底：未在显／刚重开均 no-op（净效果关闭、
/// 不得重开）。
func popoverLocalEventSchedulesDismiss(eventWindow: NSWindow?, contentWindow: NSWindow?) -> Bool {
    if let eventWindow, let contentWindow, eventWindow === contentWindow { return false }
    if popoverEventWindowLooksLikeMenuWindow(eventWindow) { return false }
    return true
}

// MARK: - UI-17D 窗口拆除决策（纯函数，可测试）

/// 窗口拆除动作（UI-17D）：dismissPopover 拆除路径三分支枚举（纯值，可测试）。
enum PopoverTeardownAction: Equatable, Sendable {
    /// popover 仍在显→直接关闭 popover（正常关闭路径）。
    case closePopover
    /// popover 显示态已被系统关闭而捕获窗仍可见→直接关闭捕获窗（孤儿窗拆除；
    /// 运行态诊断 tmp/ui16-diag.log：系统自行关闭显示态后 isShown=false，
    /// popover?.close() 为 no-op、窗口残留）。
    case closeCapturedWindow
    /// popover 已隐且捕获窗不可见（或不存在）→no-op（幂等）。
    case noOp
}

/// UI-17D：窗口拆除决策（纯决策，可测试）——
/// - popover 仍在显（isShown=true）→closePopover（正常关闭优先）；
/// - 否则捕获窗仍可见（isVisible=true）→closeCapturedWindow（孤儿拆除）；
/// - 否则→noOp（皆隐／皆无，幂等 no-op）。
/// 决策只消费布尔值（不持有窗口对象）；关闭副作用由调用方执行（分离）。
func popoverTeardownAction(popoverShown: Bool, capturedWindowVisible: Bool) -> PopoverTeardownAction {
    if popoverShown { return .closePopover }
    if capturedWindowVisible { return .closeCapturedWindow }
    return .noOp
}

// MARK: - UI-17E opening-click 误关宽限决策（纯函数，可测试）

/// UI-17E：opening-click 误关宽限决策（纯决策，可测试）——elapsed 为距最近
/// 一次 present 的秒数（now − lastPresentedAt，systemUptime 单调时钟）：
/// - elapsed 为 nil（从未 present）→ false（不跳过；实际从未 present 时身份
///   守卫已拦截，此为防御分支）；
/// - elapsed ＜ graceSeconds → true（跳过本次关闭：打开弹窗的鼠标事件与被处理
///   事件同源，关闭会致弹窗闪现即灭——运行态诊断 tmp/ui16-diag.log
///   06:00:46–47：capture visible=true 后约 19ms teardown closeCapturedWindow
///   误关新窗）；
/// - elapsed ≥ graceSeconds → false（宽限期外，照旧关闭）。
/// 决策只消费值（不持有时间对象）；now 由调用方获取后传入。
func popoverOpeningClickGraceSkips(elapsedSincePresent: Double?, graceSeconds: Double) -> Bool {
    guard let elapsedSincePresent else { return false }
    return elapsedSincePresent < graceSeconds
}

// MARK: - 弹窗控制器（共享视图模型，单一数据源）

/// 菜单栏弹窗控制器（主线程）：切换 NSPopover 显示／隐藏；内容与详情、悬浮窗
/// 共享同一 MonitorModel／PauseController（单一数据源，切换不重复采集）；独立
/// 可见状态——不改变 MonitorRuntime 入口可见档（不覆盖详情、不新增调度档，
/// 设计 V2.1 Task 1）。
@MainActor
public final class MenuPopoverController: ObservableObject {
    /// 弹窗动作（装配层接线）：保留原菜单全部操作。
    public struct Handlers {
        public var onOpenDetail: () -> Void
        public var onToggleFloating: () -> Void
        public var onOpenSettings: () -> Void
        public var onQuit: () -> Void
        public var onSummaryMetric: (MenuSummaryMetric) -> Void

        public init(onOpenDetail: @escaping () -> Void,
                    onToggleFloating: @escaping () -> Void,
                    onOpenSettings: @escaping () -> Void,
                    onQuit: @escaping () -> Void,
                    onSummaryMetric: @escaping (MenuSummaryMetric) -> Void) {
            self.onOpenDetail = onOpenDetail
            self.onToggleFloating = onToggleFloating
            self.onOpenSettings = onOpenSettings
            self.onQuit = onQuit
            self.onSummaryMetric = onSummaryMetric
        }
    }

    /// 共享视图模型（只读快照，单一数据源）。
    public let model: MonitorModel
    /// 共享运行时（暂停／悬浮窗动作经真实接线）。
    public let runtime: MonitorRuntime
    private let handlers: Handlers
    private let injectedPresenter: PopoverPresenting?
    private var realPresenter: NSPopoverPresenter?

    /// UI-14（bug 修复）兜底观察者令牌：NSApplication.didResignActive——应用失
    /// 去激活时显式关闭弹窗（唯一注册点为 init，deinit 成对移除，见两处注释）。
    private var resignObserver: NSObjectProtocol?

    /// UI-15（bug 修复）鼠标事件监视器令牌（仅生产路径注册，init 唯一注册点、
    /// deinit 成对移除，见两处注释）：全局监视器——应用外任意点击（桌面／其他
    /// 应用）；本地监视器——应用内点击（弹窗内容窗身份比较＋菜单窗跳过；块原样
    /// 返回事件）。机制与取舍详见文件头 UI-15 注释块。
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    /// 生产装配：原生 NSPopover（.applicationDefined，UI-22；外点关闭由监视器
    /// 承担）。UI-17：单页合并后无标签记忆
    /// （PopoverTabMemory 随双标签消失）。
    public convenience init(model: MonitorModel, runtime: MonitorRuntime,
                            handlers: Handlers) {
        self.init(model: model, runtime: runtime, handlers: handlers,
                  presenter: nil)
    }

    /// 测试装配：注入呈现接缝（不创建 AppKit 对象；internal 供同模块测试）。
    /// UI-17：去 tabMemory 注入（单页无标签记忆）。
    init(model: MonitorModel, runtime: MonitorRuntime, handlers: Handlers,
         presenter: PopoverPresenting?) {
        self.model = model
        self.runtime = runtime
        self.handlers = handlers
        self.injectedPresenter = presenter

        // UI-14（bug 修复：「鼠标点到其他地方的时候，弹窗没有消失」）兜底注册：
        // 应用失去激活（用户点击其他应用／窗口）时，若弹窗正在显示则显式关闭——
        // 恢复设计「外点关闭」语义，.transient 保留作双保险。防泄漏取舍：控制器
        // 长生命周期（MenuBarController.init 创建一次），本处为唯一注册点（convenience
        // init 与测试装配共用本 init），show() 反复新建 NSPopoverPresenter 不使观察
        // 者随之累积；块仅捕获 [weak self]（无强引用环），deinit 成对移除。回调复用
        // 既有 isPopoverVisible／dismiss() 路径（经 activePresenter 关闭），不触碰状态
        // 机、toggle 语义与 dismiss() 公共行为；应用内交互不使应用失活，本路径不
        // 触发。未验证：NSApp deactivate 实际触发路径无头环境无法实测，留运行态验收。
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPopoverVisible else { return }
                self.dismiss()
            }
        }

        // UI-15（bug 修复：用户复测证伪 UI-14——.transient 与 didResignActive 均
        // 不生效）鼠标事件监听兜底注册：不依赖应用激活状态、也不依赖弹窗窗 key
        // 状态（UI-14 实证失效的两条路径）。防泄漏取舍：控制器层注册（与 UI-14
        // 观察者同层，唯一注册点为本 init、deinit 成对移除）；块仅捕获 [weak self]
        // （无强引用环）；show() 每次新建 NSPopoverPresenter 不使监视器随之累积。
        // 仅生产路径注册（injectedPresenter == nil）：无头测试注入路径不创建
        // AppKit 事件监视器（随「测试替身不创建 AppKit 对象」房屋约定，亦避免
        // 真实事件监视器干扰测试断言）。关闭调度统一经 scheduleDismissFromMonitor()
        // （延后执行＋呈现器身份守卫＋幂等再核，见该方法注释）。
        if injectedPresenter == nil {
            // 全局监视器：应用外任意点击（桌面／其他应用）——事件 window 为 nil
            // → 直接调度关闭；块非隔离，经 Task { @MainActor } 跳转主 actor。
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.scheduleDismissFromMonitor()
                }
            }
            // 本地监视器：应用内点击——仅当事件窗≠弹窗内容窗且非菜单窗时调度
            // 关闭；弹窗窗内点击（页签、按钮、滚动）绝不关闭。块必须原样返回
            // 事件（不得吞事件）：return 同步执行、不等 Task 内决策。
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                Task { @MainActor in
                    guard let self else { return }
                    if popoverLocalEventSchedulesDismiss(eventWindow: event.window,
                                                         contentWindow: self.popoverContentWindow) {
                        self.scheduleDismissFromMonitor()
                    }
                }
                return event
            }
        }
    }

    deinit {
        // UI-14 防泄漏：成对移除 init 注册的兜底观察者（与注册点一一对应；块仅捕获
        // [weak self]，无「注册后永不移除」、无 show() 反复新建呈现器导致的重复注册
        // 叠加）。
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        // UI-15 防泄漏：成对移除 init 注册的全局／本地监视器（与注册点一一对应；
        // 块仅捕获 [weak self]；show() 反复新建呈现器不累积——监视器在控制器层，
        // 与呈现器无关）。
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
    }

    private var activePresenter: PopoverPresenting? {
        if let injectedPresenter { return injectedPresenter }
        return realPresenter
    }

    /// 弹窗内容窗（UI-15 内部接缝）：仅 NSPopoverPresenter（具体类）提供——本地
    /// 监视器的身份比较依赖此接缝，不改 PopoverPresenting 协议（测试记录器不受
    /// 波及）；注入路径（测试）无 AppKit 窗，该路径亦不注册监视器。
    private var popoverContentWindow: NSWindow? {
        realPresenter?.contentWindow
    }

    /// UI-15：调度关闭（监视器兜底统一出口：延后执行＋呈现器身份守卫）。
    /// UI-17C（裁定②）：执行守卫去 visible 要求——运行态诊断（tmp/ui16-diag.log）
    /// 证明系统自行关闭（isPopoverVisible=false）后外点调度被该守卫挡成 no-op，
    /// 残留窗成孤儿窗；仅保留「捕获呈现器===活跃呈现器」身份守卫。
    /// - 延后：DispatchQueue.main.async——关闭在当前事件派发／跟踪周期之后执行
    ///   （菜单安全取舍：菜单窗识别漏判时，延后关闭给 NSMenu 跟踪周期先完成的
    ///   机会；「菜单项点击完成后弹窗再关」为任务允许的行为）；
    /// - 呈现器身份守卫：调度时捕获当时活跃呈现器，执行时仅当「仍为当前活跃
    ///   呈现器」才关闭——
    ///   ① 状态栏图标竞态：监视器调度关闭＋toggle 的 dismiss 同时发生，toggle
    ///     同步先关，延后块再核 close 为安全 no-op（净效果关闭、不得重开）；
    ///   ② show() 先关旧呈现器再新建（UI-17C 裁定③）：调度后的任何新 show
    ///     使捕获的旧呈现器≠活跃呈现器 → no-op，不误关刚显示的新弹窗；
    ///   ③ 弹窗已被关闭 → close 为安全 no-op（幂等）；若窗体残留
    ///     （isShown=false 但窗仍在）close 将其清理——UI-17C 修复点。UI-22 注：
    ///     「系统自行关闭显示态」为 .transient 历史形态，改 .applicationDefined
    ///     后系统不再自动关闭，本项为防御保留。
    private func scheduleDismissFromMonitor() {
        let presenter = activePresenter
        DispatchQueue.main.async { [weak self, weak presenter] in
            guard let self else { return }
            let same = presenter === self.activePresenter
            // UI-17C（裁定②）：仅身份守卫——visible=false（系统自行关闭/孤儿窗）
            // 仍须执行关闭清理；未显示时 close 为安全 no-op（见 dismissPopover）。
            guard let presenter, same else { return }
            // UI-17E：opening-click 误关宽限期——打开弹窗的同一次鼠标事件与被
            // 处理事件同源（global／local 监视器调度同一点击），Task 延后到
            // show 之后才执行，捕获的呈现器已是新呈现器、身份守卫放行，会把刚
            // 开的窗口关掉（弹窗闪现即灭；运行态诊断 tmp/ui16-diag.log
            // 06:00:46–47：capture visible=true 后约 19ms teardown
            // closeCapturedWindow 误关新窗）。宽限期内跳过本次关闭（期间外点
            // 不关；下一次点击即关）；宽限期外照旧关闭（三分支决策见
            // dismissPopover）。仅真实呈现器路径（注入路径不注册监视器，防御
            // 性核对）。
            if let real = realPresenter, real === presenter {
                let elapsed = real.lastPresentedAt.map { ProcessInfo.processInfo.systemUptime - $0 }
                if popoverOpeningClickGraceSkips(elapsedSincePresent: elapsed,
                                                 graceSeconds: NSPopoverPresenter.openingClickGraceSeconds) {
                    return
                }
            }
            presenter.dismissPopover()
        }
    }

    /// 弹窗当前是否显示（独立可见状态；不影响入口可见档）。
    public var isPopoverVisible: Bool { activePresenter?.isPopoverVisible ?? false }

    /// 单击切换（菜单栏按钮动作）：已显示→隐藏，未显示→显示。
    public func toggle(anchor: NSView? = nil) {
        if isPopoverVisible { dismiss() } else { show(anchor: anchor) }
    }

    /// 显示弹窗：内容惰性构建（共享同一 MonitorModel，单一数据源）。
    public func show(anchor: NSView? = nil) {
        let presenter: PopoverPresenting
        if let injectedPresenter {
            presenter = injectedPresenter
        } else {
            // UI-17C（裁定③）：新建呈现器前先关旧呈现器——杜绝多弹窗/孤儿窗
            // 叠加（运行态诊断：反复 show 产生多呈现器、孤儿窗叠加，点图标
            // 实际是 show 新弹窗）；已隐藏弹窗的 close 为安全 no-op。
            realPresenter?.dismissPopover()
            let real = NSPopoverPresenter()
            realPresenter = real
            presenter = real
        }
        presenter.present(anchor: anchor) { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(MenuPopoverContent(controller: self, model: self.model,
                                              pauseControl: self.runtime.pauseControl))
        }
    }

    /// 隐藏弹窗。
    public func dismiss() {
        activePresenter?.dismissPopover()
    }

    // UI-17：selectTab 已删除——单页合并（V1.1）后无页签与标签记忆 UI。

    // MARK: 动作（保留原菜单全部操作）

    public func openDetail() { handlers.onOpenDetail() }
    public func toggleFloating() { handlers.onToggleFloating() }
    public func openSettings() { handlers.onOpenSettings() }
    public func quit() { handlers.onQuit() }
    public func selectSummaryMetric(_ metric: MenuSummaryMetric) { handlers.onSummaryMetric(metric) }

    /// 暂停／继续监控（原菜单「暂停监控」操作）：经运行时真实接线（暂停明确
    /// 显示暂停时间、不把旧值当实时值，设计 §2.1）。
    public func togglePause() {
        Task { @MainActor in
            if runtime.isPaused {
                await runtime.resume()
            } else {
                await runtime.pause()
            }
        }
    }
}

// MARK: - 弹窗顶部／底部文案（纯函数，可测试）

/// 内存总量文案：有效总量按 GiB 一位小数；缺失或非有限显示「—」（不造数）。
public func popoverMemoryText(_ totalBytes: Double?) -> String {
    guard let totalBytes, totalBytes.isFinite else { return "—" }
    return String(format: "%.1f GiB", totalBytes / 1_073_741_824)
}

/// 弹窗顶部信息（机型芯片内存，设计 V2.1 Task 1「顶部机型芯片内存」）：
/// 不可读项显示「—」（不造数）。
public func popoverHeaderInfoText(machineModel: String?, chipName: String?,
                                  memoryTotalBytes: Double?) -> String {
    "机型 \(machineModel ?? "—") · 芯片 \(chipName ?? "—") · 内存 \(popoverMemoryText(memoryTotalBytes))"
}

/// 弹窗底部刷新状态：暂停显式标注暂停时间与冻结（状态文字，不把旧值当实时值，
/// 设计 §2.1）；尚无帧显示「尚未」（不造数）。
public func popoverFooterStatusText(receivedAt: Date?, isPaused: Bool,
                                    pausedElapsed: String) -> String {
    if isPaused {
        return "已暂停 \(pausedElapsed)（数值冻结，非实时）"
    }
    guard let receivedAt else { return "尚未收到数据" }
    return "更新于 \(receivedAt.formatted(date: .omitted, time: .standard))"
}

// MARK: - 弹窗内容（SwiftUI，复用详情风格＋D9 修订 V1.2 排布调整）

/// 弹窗内容（V2.1 设计＋UI-09 D9 修订 V1.2＋UI-17 单页合并 V1.1）：
/// - 顶部：机型芯片内存＋设置／更多（「更多」保留原菜单全部操作：摘要指标切换、
///   暂停／继续监控、设置、退出）；
/// - 中部（UI-17 单页＋UI-17B）：CompactSystemPanel（紧凑三段 CPU／GPU／内存；
///   UI-17B 裁定①仅去内部 ScrollView 包装，其余零改动）→ CompactThermalPanel
///   「风扇」「温度」紧凑分组（UI-17B 裁定②：风扇在温度前；命名温度传感器
///   左名称右数值 12 pt 等宽行＋悬停来源／60 秒最高；风扇名称左、RPM min–max
///   右同款行；V1.6 未命名簇隐藏 D13①）；双标签分段控件与标签记忆 UI 已移除
///   （不再嵌 HardwareView）；
/// - 底部：刷新状态、悬浮窗、打开详情；
/// - 单一数据源：读同一 MonitorModel 每快照缓存（不新增采集／定时器）；
/// - 紧凑分层、等宽数值、滚动适配（UI-17B 裁定①：整页单一 ScrollView，外层
///   滚动兜底；「尽量一屏」靠内容紧凑）、语义色支持深浅色；
/// - 尺寸（D9 修订 V1.2 ④）：宽 400 pt 不变、高 900 pt（contentSize 单一来源）。
struct MenuPopoverContent: View {
    /// 弹窗内容尺寸（D9 修订 V1.2：400×900）。单一来源：NSPopoverPresenter
    /// contentSize 与本视图 body 框架均引用 popoverContentSize。
    static let contentSize = popoverContentSize

    @ObservedObject var controller: MenuPopoverController
    @ObservedObject var model: MonitorModel
    @ObservedObject var pauseControl: PauseController

    var body: some View {
        // UI-17B 裁定①：整页单一 ScrollView——滚动兜底只有外层一个；内层
        // CompactSystemPanel／CompactThermalPanel 的 ScrollView 已移除。
        // 裁定②：分组顺序 系统状态→风扇→温度（风扇在温度前，见
        // CompactThermalPanel body）。「尽量一屏」靠内容紧凑实现。
        ScrollView {
            VStack(spacing: 8) {
                header
                Divider()
                CompactSystemPanel(model: model)
                Divider()
                CompactThermalPanel(model: model)
                Divider()
                footer
            }
            .padding(10)
            .frame(width: Self.contentSize.width)
        }
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MacHealthMonitor").font(.headline)
                Text(popoverHeaderInfoText(machineModel: model.staticInfo.machineModel,
                                           chipName: model.staticInfo.chipName,
                                           memoryTotalBytes: validMemoryTotal()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            // UI-19（V19 主界面改版）：「设置」左侧加「主界面」按钮——同款
            // Button＋.controlSize(.small)，动作既有 controller.openDetail()
            // （打开主界面）；header 之外弹窗内容零改动。
            Button("主界面") { controller.openDetail() }
                .controlSize(.small)
            Button("设置") { controller.openSettings() }
                .controlSize(.small)
            moreMenu
        }
    }

    /// 「更多」：保留原菜单全部操作（摘要指标切换、暂停／继续监控、设置、退出）。
    private var moreMenu: some View {
        Menu("更多") {
            Menu("摘要指标") {
                ForEach(Array(MenuSummaryMetric.allCases.enumerated()), id: \.offset) { _, metric in
                    Button(metric.rawValue) { controller.selectSummaryMetric(metric) }
                }
            }
            Button(pauseControl.isPaused ? "继续监控" : "暂停监控") {
                controller.togglePause()
            }
            Button("设置…") { controller.openSettings() }
            Divider()
            Button("退出 MacHealthMonitor") { controller.quit() }
        }
        .fixedSize()
    }

    // UI-17：tabs（双标签分段控件）与 content（页签切换，含 HardwareView .popover
    // 嵌入）已删除——弹窗单页合并（V1.1）：CompactSystemPanel＋CompactThermalPanel
    // 直接堆叠（见 body）；标签记忆 UI 随 PopoverTabMemory 删除。

    private var footer: some View {
        HStack(spacing: 8) {
            Text(popoverFooterStatusText(receivedAt: model.snapshotReceivedAt,
                                         isPaused: pauseControl.isPaused,
                                         pausedElapsed: pauseControl.pausedElapsedText))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
            Spacer()
            // 悬浮窗标签读取运行时当前状态（渲染时刷新；非 @Published，随快照
            // 到达重渲染更新——尽力而为，记录在任务报告）。
            Button(controller.runtime.isFloatingVisible ? "隐藏悬浮窗" : "显示悬浮窗") {
                controller.toggleFloating()
            }
            .controlSize(.small)
            Button("打开详情") { controller.openDetail() }
                .controlSize(.small)
        }
    }

    /// 有效内存总量（仅取有效且有限值；不造数）。
    private func validMemoryTotal() -> Double? {
        guard let metric = model.snapshot?[MetricID(rawValue: "memory.totalBytes")],
              metric.state == .valid, let value = metric.value, value.isFinite else { return nil }
        return value
    }
}
