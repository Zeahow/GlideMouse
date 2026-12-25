# 成熟方案调研与原型差距

调研日期：2026-12-17。此调研是在首版原型之后补做，不是原型开发之前的依据。以下明确区分已查源码/文档和待验证项；上游 main/master 内容会变化。

## 可直接验证的替代品

### Mac Mouse Fix

最接近本项目最初的功能范围。官方网站明确演示：按住按钮 4 上拖进入 Mission Control、左右拖动切换桌面或全屏应用；有基于动量的平滑滚轮。网站公布 30 个实际使用日的免费试用。鼠标具体按键能否识别、两个侧键能否同时按用户习惯映射，需要真实设备验证。

- 功能演示：https://macmousefix.com
- 项目与按钮映射说明：https://github.com/noah-nuebling/mac-mouse-fix
- 自定义 MMF 许可证：https://raw.githubusercontent.com/noah-nuebling/mac-mouse-fix/master/License

没有查完 MMF 的底层手势源码，也没有安装测试该软件。不能声称它已在本机验证稳定。许可证不是 MIT，复制/发布衍生应用有条件，不应直接整段复制来换壳发布。

### LinearMouse

适合参考公开事件处理、权限和滚轮架构；并非已经确认与所有侧键拖动需求一一对应的替代品。

已读源码：

- 辅助功能说明：https://github.com/linearmouse/linearmouse/blob/main/ACCESSIBILITY.md
- 实际 tap：https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/EventTap/EventTap.swift
- 权限能力 watchdog：https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/EventTap/GlobalEventTapWatchdog.swift
- 滚轮反转：https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/EventTransformer/ReverseScrollingTransformer.swift
- 平滑核心：https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/EventTransformer/SmoothedScrollingEngine.swift
- MIT 许可证：https://raw.githubusercontent.com/linearmouse/linearmouse/main/LICENSE

观察：

1. 文档要求 Accessibility，没有将单独 Input Monitoring 授权列为必需步骤。
2. 使用 `.cghidEventTap`、`.defaultTap`；以实际 `tapCreate` 是否成功判断能力，而不是先硬性要求两个 permission preflight 都为 true。
3. 超时重新启用时尊重用户的主动停用状态；无效 Mach port 单次报告；每 5 秒检查意外禁用。
4. 独立 watchdog 每 10 秒在后台尝试创建探测 tap。源码明确指出权限 API 可能缓存已撤销的授权。异步结果有世代 ID，防止停止/重启后的旧结果影响新状态。
5. 反转 transformer 不以 `IsContinuous` 直接排除事件。设备选择和反转变换应分层。
6. 平滑核心有 touching/momentum 会话、began/changed/ended 等阶段、高频碎片输入投影、反向刹车和重新接续，不是简单把累计 delta 指数衰减完。

MIT 可作为后续合法复用的候选，但若复用源码必须保留版权和许可声明；此轮仅调研，未复制上游实现。

### Mos

已读当前 README 与权限探测/调度模块。README 覆盖平滑滚动、双轴反转、按应用配置和按钮重映射。不能只根据“滚轮工具”印象认定当前版本没有按键功能。

- README：https://github.com/Caldis/Mos
- 权限能力探测：https://raw.githubusercontent.com/Caldis/Mos/master/Mos/Utils/InputPermissionProbe.swift
- 权限采样调度：https://raw.githubusercontent.com/Caldis/Mos/master/Mos/Utils/InputPermissionMonitor.swift
- 可撤销 lease：https://raw.githubusercontent.com/Caldis/Mos/master/Mos/Utils/InputPermissionGate.swift
- 部分滚动工具函数：https://raw.githubusercontent.com/Caldis/Mos/master/Mos/ScrollCore/ScrollUtils.swift

观察：

1. 探测通过尝试建立 `.cgAnnotatedSessionEventTap` 的 `.defaultTap`，成功后立即 invalidate；不需要挂到 run loop 才判断能力。
2. 采样调度与阻塞系统调用分开；成功续约 15 秒 lease，失败快速复核，再进入恢复间隔；异步结果不能影响已经停止的会话。
3. synthetic scroll 有标记；考虑远程输入和目标应用变化，避免多次平滑。
4. `ScrollUtils.swift` 本身不是完整的鼠标/触控板识别实现，不能把对 continuous 的某处判断当成整个设备识别方案。

README 标注 CC BY-NC 4.0；未计划复制其源码。完整设备识别和 scroll adapter 尚待进一步阅读。

### Scroll Reverser：权限与设备识别的直接参考

- https://pilotmoon.com/scrollreverser

网站明确说 2.0 起只需要 Accessibility，不再需要 Input Monitoring；不再借助 gesture event tap 识别触控板，而是直接读取设备信息。网站把旧 gesture tap 的不稳定列为以往可靠性问题来源。说明“所有鼠标工具必须单独申请 Input Monitoring”的结论不成立。

## 必须纠正的原型认识

- `AXIsProcessTrusted && CGPreflightListenEventAccess` 不应当在没有尝试真实 active tap 之前被当作唯一硬门槛。
- “没有 tap”能证明原型当前不能改写滚轮，但不能仅凭它确定缺的就是 Input Monitoring。
- `IsContinuous != 0` 直接完全透传同时跳过反转，可能误排除驱动生成的连续鼠标滚动。要先识别设备，再分别决定是否平滑、是否反转。
- 只检查 `tapIsEnabled` 不能完全验证权限还有效或事件实际还在流入；成熟实现还会做真实能力探测。
- 原型 80 个核心断言没有覆盖 TCC、真实设备识别、实际事件 tap 和具体应用滚动兼容性，不代表这些方面已经通过验证。
- ad-hoc 签名默认指定要求含 cdhash，本地重建可能使旧授权失效。测试路径和签名身份必须稳定；不能通过偷偷重置 TCC 来掩盖问题。

## 2026-12-17 追加：设备识别源码核查与 0.2.0 实施

进一步阅读：

- https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/Device/Device.swift
- https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/Device/DeviceManager.swift
- https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/Device/EventDeviceSnapshot.swift
- https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/EventTransformer/EventTransformerManager.swift

确认 LinearMouse 用 `CGEventCopyIOHIDEvent` 与 `IOHIDEventGetSenderID` 将 CGEvent 关联到设备 registry ID；这些是私有/非承诺 SPI。其设备分类采用 HID TouchPad conformance，有 Magic Mouse 例外；普通公开 CGEvent 的 continuous 字段不是设备身份。其 snapshot 还存在 last-active 回退，这不适合“触控板严格不改”的目标。

0.2.0 采用独立实现的精确 sender ID + IORegistry 属性路由，桥接以 dlsym 检查存在。未知连续事件不修改；提供明确可关闭的非连续兼容回退。不使用 last-active 猜测。私有桥接不可用、驱动丢失来源或未知设备时仍有限制。

实际原生 CGEvent 测试还证实两个容易忽略的字段行为：固定小数字段不能将整数 getter 的 raw bits 直接交给整数 setter；line setter 会连带改写 point/fixed 字段，精确字段必须最后写入。0.2.0 对两者已修正。

候选构建与签名检查通过，80 个原有核心断言和 133 个新增原生/路由/阶段/授权策略断言通过。新增阶段模型与后台真实能力探测已实现，输入监控不再是 active tap 的无条件硬门槛。没有直接复制上游实现；核心采取位移守恒滤波，不宣称与 LinearMouse 的速度/加速度模型手感相同。

这些测试不验证系统 TCC、真实设备 sender ID 保留、各应用滚动兼容性或长期稳定性。完整 XCTest 仍因本机缺框架而未执行。实际授权/鼠标操作/睡眠重连回归仍需要完成。

## 0.2.1：固定本机签名身份与限量诊断

已创建 10 年有效期的 `GlideMouse Local Development` 本地代码签名证书。私钥在用户登录/默认钥匙串；项目只保留公开证书和指纹。用户级信任仅针对 codeSign。构建指定要求固定为 `identifier local.GlideMouse + certificate leaf hash`，不再包含 per-build cdhash；缺失固定身份时拒绝构建，不回退临时签名。

实际签名回归测试修改临时 app 的版本号，确认 code hash 改变而 designated requirement 完全相同，新旧构建都通过原要求校验；临时构建随后清理。重新运行 setup 只复用该身份，没有再次生成证书。

从旧 ad-hoc 身份切换后仍需要用户重新添加当前 app 权限一次；此后普通更新在保持证书和私钥时不会因代码哈希变化而改变身份匹配。没有改写或重置 TCC。

不新增逐事件或轮询磁盘日志；最近状态只在内存。权限检查改为 5 秒，监听创建失败按 1/2/4/8/15 秒退避，减少重复系统请求。macOS 自己的系统日志仍由系统管理。

## 后续建议

1. 先用 Mac Mouse Fix 的试用版对照实际鼠标和原有动作，作为功能与手感的基准；不自动安装或付费。
2. 若仍坚持自研，先完成实际能力探测、设备识别、签名/授权流程与滚动阶段的设计，再继续发布原型。
3. 优先考虑借鉴或依许可复用 MIT 的 LinearMouse 底层组件；不把其他自定义/非商业许可项目默认视为任意可用。
4. 对真实侧键、滚轮、前台应用切换、睡眠和蓝牙重连建立可重复人工回归，再做数小时/数天长期测试。

当前运行的原型不等于稳定替代品。研究结论并不证明任何候选产品在本机绝不会出问题。

## 2026-12-18：被动输入与独立滚动输出

本轮补查 Apple event-tap 位置/回调说明、MMF 的 MFEventTap.h 注释，以及 LinearMouse 的 EventThread/SmoothedScrollingTransformer。

- `listenOnly` 保证不修改事件，不保证补回已经被上游过滤掉的事件。head/tail 只描述同一 location 与既有 tap 的位置，不能据此假设不同 Mach port 回调交错顺序。
- MMF 注释记录不同 tap 会成批收到事件，而非逐个交错。其传感 tap 的具体选型不是被动送达的可靠性保证，不能整段复制其受限源码。
- 最强的拆分是：HID head 的 listenOnly 接收完整按钮/位移序列，session 下游过滤器只处理按钮与滚轮。识别不得拼接两个回调来源；上下文敏感的过滤决定必须在过滤器里成对保持。
- HID/session 时间戳可能重写，因此不以时间戳作为跨端口身份。0.2.5 用独立、逐按钮的流内序号在监听世代内关联过滤决定，并在禁用/重建时清除世代。此关联仍依赖两条按钮流完整；漏掉整次按压而没有禁用通知不能被静态证明绝不发生。
- 平滑动画、CGEvent 构造/发送要从输入关键路径移走。0.2.5 采用独立 serial output queue、有界数值邮箱和只在会话活动时运行的 120 Hz timer；输入回调不等待发送完成。
- Apple 的 location 文档没有承诺旧 scroll 坐标必然会或不会移动指针。LinearMouse 每帧新建滚轮事件，没有持续复制最初的滚轮坐标。0.2.5 在输出队列采样新指针位置，避免持续覆盖旧坐标，但不据此宣称已证明抽搐根因；滚动命中目标和真正指针位置还需分别验证。

来源：
- [Apple tap 创建](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:))
- [Apple listenOnly](https://developer.apple.com/documentation/coregraphics/cgeventtapoptions/listenonly)
- [Apple HID 位置](https://developer.apple.com/documentation/coregraphics/cgeventtaplocation/cghideventtap)
- [Apple session 位置](https://developer.apple.com/documentation/coregraphics/cgeventtaplocation/cgsessioneventtap)
- [Apple event location](https://developer.apple.com/documentation/coregraphics/cgevent/location)
- [MMF 事件端口注释](https://raw.githubusercontent.com/noah-nuebling/mac-mouse-fix/master/Helper/Core/Coordinate/MFEventTap.h)
- [LinearMouse EventThread](https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/EventTap/EventThread.swift)
- [LinearMouse 平滑输出](https://raw.githubusercontent.com/linearmouse/linearmouse/main/LinearMouse/EventTransformer/SmoothedScrollingTransformer.swift)
