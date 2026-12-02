# spec

spec 是当前真相的快照：整体连贯，自上而下分层，简洁、直达要点。只写现在的决定和想要的行为，不记录变更过程；决定变了就直接改写原文，历史交给 git。

这个文件夹声明这个 app 想要是什么样子。代码围绕它来写；agent 开工前先读 `product.md` 和要动的模块那一份。

## 规则

1. 先 spec 后代码：改变使用者能观察到的行为、或新增、推翻一条关键决定的改动，先在对应文档里写好决定、原因和想要的行为，再实现。
2. 同步：改变行为的实现，在同一次改动里更新对应文档，包括“与现状的差异”。只改内部实现、行为不变的，不用动 spec。
3. 不一致是缺陷：spec 和代码对不上，要么改代码，要么改 spec，不能放着；一时改不了，就写进“与现状的差异”。
4. 一件事只有一个归属：在一份文档里定义，其他文档只写“见 xxx.md”，不重复。
5. 分层：`product.md` 在最上层，模块文档从它展开，不能和它矛盾。发现冲突先解决再动手；解决之前以 `product.md` 为准。
6. 谁能定：关键决定和“待定”由 Lanjun 定。agent 可以提议，写进“待定”并标“提议”，不能自己悄悄定下或改掉。
7. 决定带原因：每条决定下一行写原因。查不到原因写“未记录”，自己的推断标“推断”，不编。
8. 快照，不是日志：一律用现在时。推翻决定就直接改写原文，不留旧决定、日期、“之前 / 不再 / 这一轮”这类说法。
9. 长度：每份文档不超过 70 行。超了先删细节，删不动再拆分，并更新下面的列表。
10. 不进 spec：类名、函数签名、算法步骤、待调的参数、实测过程、任务清单。数值只在它本身就是决定时写。实测细节放 `docs/`，spec 引用它。
11. “与现状的差异”只写 main 上代码和 spec 的差距，一条一行，不写原因和过程；差距消除就删掉那条，全部消除写“无”。
12. “待定”只列现在没定的问题；定了就把结论写进“关键决定”或“想要的行为”，并从“待定”删掉。已经按提议实现、只等确认的条目以“提议（已实现，只等确认）：”开头，排在最前，不另分小标题。

## 文档（自上而下）

- `product.md`：产品定位、范围、全局原则。
- `connection-and-login.md`：认证方式、服务端密钥首次固定、主机网络检查。`RFBSecurity`、`HostKeyTrust`、`HostPolicy`。
- `protocol-and-decoding.md`：RFB 握手、消息、编码解码，和 Mac 剪贴板之间的文字。`RFBBase`（含 `AppleClipboard`）、`RFBClient`、`RFBDecoders`、`RFBCore`、`MacClipboardSync`、`SessionController+MacClipboard`、`App/SystemPasteboard`。
- `session-and-input-pacing.md`：连接生命周期、重连、输入的排队和发送节奏。`DuoVNCSession`（`SessionController`、`InputPacer`、`SessionOverlay`）、`ReconnectPolicy`、`App/NetworkMonitor`、`App/ConnectionHUDView`。
- `pointer-and-gestures.md`：触控板手势、光标、放大镜、本地缩放。`PointerEngine`、`GestureRouting`、`LoupeGeometry`、`App/PointerInputController`、`App/OneFingerTouchRecognizer`、`App/LoupeView`、`App/ZoomBadgeView`。
- `multi-finger-gestures.md`：三指滑动对应的 Mac 快捷键、和其他手势的互斥规则。`PointerEngine`（多指部分）、`TrackpadSwipe`、`App/MultiFingerTouchRecognizer`。
- `keyboard-and-toolbar.md`：打字、密码、修饰键、工具栏按钮、剪贴板。`KeyMapper`、`HardwareKeyMap`、`ModifierLatch`、`ControlTree`、`ToolbarStyle`、`App/KeyInputView`、`App/KeyStripView`、`App/GlassKey`、`App/SecureEntryViewController`、`SavedPassword`、`App/DeviceOwnerAuthenticator`。
- `dictation.md`：口述面板，把手机上口述、打字或粘贴的一段文字作为按键发到 Mac。`App/DictationViewController`。
- `layout-and-viewport.md`：屏幕分区、折叠姿态、视口几何。`LayoutEngine`、`FoldLayout`、`SessionLayout`、`ToolbarLayout`、`CategoryRowLayout`、`Viewport`、`App/DuoHardware`。
- `sound.md`：试验功能“播放 Mac 的声音”：加密会话、媒体请求、频率限制、播放和音频会话的归属。`RFBMedia`、`SessionController+Sound`、`SoundStartLimit`、`SoundPlayer`、`App/AudioSessionOwner`。
- `rendering.md`：画面和光标的绘制、画面诊断记录。`App/FramebufferMetalView`、`App/CursorOverlayView`、`CursorImage`、`DiagnosticsLog`。
- `hosts-and-settings.md`：首页、主机列表、添加和编辑、自动连接、密码保存、设置页。`HostStore`、`SecretStore`、`HomeLogic`、`HostImport`、`NearbyMacs`、`NameResolver`、`App/AppModel`、`App/HostListView`、`App/HostEditView`、`App/NearbyMacBrowser`、`App/SettingsView`。
- `home-preview.md`：首页的桌面预览：存哪一帧、存在哪、怎么保护、何时删除。`DesktopPreview`、`PreviewStore`、`SessionController`（捕获）、`App/AppModel`、`App/HostListView`。
- `picture-in-picture.md`：试验，默认关闭：切到后台时把桌面放进系统画中画浮窗、期间保持连接。`App/SessionPictureInPicture`、`DiagnosticsLog`（画中画事件）。
- `widgets.md`：主屏小组件：两种尺寸、显示哪台 Mac、和 app 共享什么、点按怎么连接。`WidgetSnapshot`、`SharedContainer`、`AppLink`（connect）、`Widget/`、`App/AppModel`、`App/HostListView`。
- `shortcuts-and-controls.md`：快捷指令和 Siri 的“连接 Mac”动作、控制中心和锁屏的控件：选哪台、怎么交给 app 连接、不带什么。`LinkInbox`、`Widget/MacIntents`、`Widget/ConnectControl`、`App/AppLinkInbox`。
- `performance-overlay.md`：会话里的性能数据窗口：指标的量法、结论规则、历史曲线、入口。`SessionStats`、`StatsHistory`、`RFBUpdateTiming`、`App/StatsOverlayView`。
- `demo-and-tools.md`：演示模式、测试和调试工具、构建配置。`RFBMockServer`、`RFBMockOracle`、`rfbmock`、`rfbprobe`、`App/DebugLaunch`、`App/GestureScriptPlayer`、`tools/`、`scripts/`。

## 界面文案

- 归属：协议层（`RFB*` target）不放界面文案；表示层模型（`DuoVNCKit`、`DuoVNCSession` 里的工具栏标签、遮罩、失败说明、地址说明、性能行）和 App 放，同一句话只写在一处。
- 语言：源文字写英文，简体中文是 String Catalog 里的译文；新增一条文字的做法和漏翻检查见 `App/README.md`。
- 标点：一句的状态行和 toast 不加句号，多句的弹窗说明加句号；引用按钮或菜单名用“”，不用「」（提议，见 `product.md` 待定）。

## 每份模块文档的结构

目的、关键决定（一行决定，下一行原因）、想要的行为（可检验的现象）、不做、待定、与现状的差异。
