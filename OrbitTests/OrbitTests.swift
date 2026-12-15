//
//  OrbitTests.swift
//  OrbitTests
//
//

import Testing
import AppKit
import SwiftUI
import UniformTypeIdentifiers
@testable import Orbit

/// 被测的代码默认都隔离在主 actor 上，测试也跑在那里。
@MainActor
struct OrbitTests {

    private func withShortcutSettings<T>(
        letters: Bool = false,
        numbers: Bool = false,
        _ body: () -> T
    ) -> T {
        let previousLetters = OrbitPreferences.letterShortcutsEnabled
        let previousNumbers = OrbitPreferences.numericShortcutsEnabled
        OrbitPreferences.letterShortcutsEnabled = letters
        OrbitPreferences.numericShortcutsEnabled = numbers
        defer {
            OrbitPreferences.letterShortcutsEnabled = previousLetters
            OrbitPreferences.numericShortcutsEnabled = previousNumbers
        }
        return body()
    }

    /// 等到条件成立，或者超时。代替固定时长的 sleep：机器忙的时候固定时长不够，
    /// 闲的时候又白等。
    private func eventually(
        within timeout: Duration = .seconds(3),
        _ condition: () -> Bool
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard clock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// 环上有没有 Orbit 那张卡，是一个用户偏好。
    ///
    /// `OrbitRingViewModel` filters the card out in `init` when the preference
    /// is off, so a test that builds a ring containing it pins the setting
    /// first. The tests share one settings store, so the previous value is put
    /// back afterwards — telling "never written" apart from "written false",
    /// because the preference defaults to true.
    private func withOrbitCard<T>(shown: Bool, _ body: () -> T) -> T {
        let key = "showOrbitCard"
        let previous = OrbitPreferences.store.object(forKey: key)
        defer {
            if let previous {
                OrbitPreferences.store.set(previous, forKey: key)
            } else {
                OrbitPreferences.store.removeObject(forKey: key)
            }
        }
        OrbitPreferences.showOrbitCard = shown
        return body()
    }

    @Test func shortcutKeyRejectsMixedModifierFlags() {
        let alternate = ShortcutKey.alternate
        #expect(alternate.isDown(in: [.maskAlternate]))
        #expect(alternate.conflictsWithAnotherModifier(in: [.maskAlternate, .maskShift]))
        #expect(!alternate.conflictsWithAnotherModifier(in: [.maskAlternate]))
    }

    /// `.disabled` 的掩码是空集，而 `OptionSet.contains([])` 恒为 `true`。
    /// 一旦这层保护被拿掉，"关闭取消选择键"会退化成"永远按着"。
    @Test func optionalShortcutNeverCountsAsPressed() {
        let absent = ShortcutKey.none
        #expect(!absent.isDown(in: []))
        #expect(!absent.isDown(in: [.maskCommand, .maskShift]))
        #expect(!absent.conflictsWithAnotherModifier(in: [.maskCommand, .maskShift]))
    }

    /// 非修饰键的事件位（例如数字键盘标志）不该让触发手势失效。
    @Test func unrelatedEventFlagsDoNotCountAsCompetingModifiers() {
        let control = ShortcutKey.control
        #expect(control.isDown(in: [.maskControl, .maskNumericPad]))
        #expect(!control.conflictsWithAnotherModifier(in: [.maskControl, .maskNumericPad]))
        #expect(control.conflictsWithAnotherModifier(in: [.maskControl, .maskCommand]))
    }

    @Test func onlyRealModifiersAreAssignable() {
        #expect(!ShortcutKey.usableForSummon.contains(.none))
        #expect(ShortcutKey.usableForSummon.count == ShortcutKey.allCases.count - 1)
    }

    /// 中心区域只在悬停阶段接收拖放；松手之后不该再响应。
    @Test func onlyHoveringPhasesReceiveTheDrop() {
        #expect(!DropLifecycle.resting.acceptsHover)
        #expect(DropLifecycle.sharing.acceptsHover)
        #expect(DropLifecycle.trashReady.acceptsHover)
        #expect(!DropLifecycle.processing.acceptsHover)
    }

    /// 窗口表里绝大多数条目都不是「用户心里的那种窗口」。
    ///
    /// This predicate decides whether an app reaches the ring at all, so each
    /// rejected shape here is an app that would otherwise show up as a card
    /// with nothing behind it.
    @Test func onlyRealWindowsCountTowardsAnAppHavingWindows() {
        func window(
            layer: Int = 0,
            alpha: Double = 1,
            width: CGFloat = 400,
            height: CGFloat = 300
        ) -> [String: Any] {
            [
                kCGWindowLayer as String: layer,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: [
                    "X": 0, "Y": 0, "Width": width, "Height": height,
                ] as [String: Any],
            ]
        }

        #expect(WindowServerInspector.qualifiesAsWindow(window()))
        // 菜单栏、Dock、悬浮面板都在非 0 层。
        #expect(!WindowServerInspector.qualifiesAsWindow(window(layer: 25)))
        // 完全透明的窗口在屏幕上等于不存在。
        #expect(!WindowServerInspector.qualifiesAsWindow(window(alpha: 0)))
        // 自动填充气泡这类小面板不足以让一个应用值得切过去。
        #expect(!WindowServerInspector.qualifiesAsWindow(window(width: 120, height: 80)))
        #expect(!WindowServerInspector.qualifiesAsWindow([:]))
    }

    /// 尺寸门槛必须和预览侧共用一个来源，否则会出现「环上有卡片、预览说没窗口」。
    @Test func windowSizeThresholdIsSharedWithThePreview() {
        let size = OrbitPreferences.minimumRealWindowSize
        #expect(WindowServerInspector.qualifiesAsWindow([
            kCGWindowLayer as String: 0,
            kCGWindowBounds as String: [
                "X": 0, "Y": 0, "Width": size.width, "Height": size.height,
            ] as [String: Any],
        ]))
    }

    /// 关掉最后一个窗口的应用会在 0 层留下一个够大的无标题窗口：Sequel Ace 是
    /// 500×500，Terminal 是 260×330。尺寸和层级都拦不住，只有标题能。
    ///
    /// This is the shape that puts a card on the ring whose preview then says
    /// "No windows to preview". The title test only runs when Screen Recording
    /// makes titles readable, so both answers have to hold.
    @Test func untitledPlaceholderWindowsAreDroppedOnlyWhenTitlesAreReadable() {
        func window(title: String? = nil) -> [String: Any] {
            var window: [String: Any] = [
                kCGWindowLayer as String: 0,
                kCGWindowBounds as String: [
                    "X": 0, "Y": 0, "Width": 500, "Height": 500,
                ] as [String: Any],
            ]
            if let title { window[kCGWindowName as String] = title }
            return window
        }

        // 读不到标题时只能放行，否则每个应用都会被当成没有窗口。
        #expect(WindowServerInspector.qualifiesAsWindow(window()))

        #expect(!WindowServerInspector.qualifiesAsWindow(window(), requiringTitle: true))
        #expect(!WindowServerInspector.qualifiesAsWindow(window(title: ""), requiringTitle: true))
        #expect(WindowServerInspector.qualifiesAsWindow(
            window(title: "Orbit — -zsh — 80×24"),
            requiringTitle: true
        ))
    }

    /// 藏掉当前窗之后只剩空壳窗，就该空着，而不是端出一张纯白卡。
    ///
    /// 微信正是这个形状：主窗 1196×904（实测方差 30.2）和一扇 280×380 的空壳
    /// （实测 8.5），两扇都在 0 层、都叫 "WeChat"、都过得了尺寸门槛。人在微信里
    /// 唤出环时主窗被当作当前窗藏起来，空白过滤器又因为"只剩一扇"而放行——面板
    /// 给出一张白卡，`selectedWindowTarget` 也跟着指向那扇壳，切过去等于原地不动。
    ///
    /// The concession that lets a lone flat window through is still right for an
    /// app you are *not* in — it may honestly have nothing better — so both
    /// answers have to hold.
    @Test func aLoneBlankWindowIsKeptOnlyWhenNoCurrentWindowWasHidden() {
        func preview(_ id: CGWindowID, variance: Double) -> WindowPreview {
            WindowPreview(
                id: id,
                title: "WeChat",
                frame: CGRect(x: 0, y: 0, width: 280, height: 380),
                image: nil,
                aspectRatio: 280.0 / 380.0,
                scale: 2,
                contentVariance: variance,
                isStale: false
            )
        }

        let shell = preview(989, variance: 8.5)
        let main = preview(997, variance: 30.2)

        // 人在微信里：主窗被藏，只剩空壳——宁可空着。
        #expect(WindowPreviewService.droppingBlankWindows([shell], hidCurrentWindow: true).isEmpty)

        // 人在别的应用里：没藏任何东西，这扇淡窗就是它能给的全部。
        #expect(
            WindowPreviewService.droppingBlankWindows([shell], hidCurrentWindow: false)
                .map(\.id) == [989]
        )

        // 有真窗口时，两种情形都只留真窗口。
        for hid in [true, false] {
            #expect(
                WindowPreviewService.droppingBlankWindows([main, shell], hidCurrentWindow: hid)
                    .map(\.id) == [997]
            )
        }
    }

    /// 原生标签页（同一组标签的几扇窗位置大小完全一样）不算空白。
    ///
    /// 实测：Ghostty 里一个只有一行提示符的标签页亮度标准差是 11.3，低于 12，
    /// 以前会被当成空壳从预览里丢掉，哪一页被丢取决于它屏幕上恰好有多少字。
    @Test func nativeTabsAreNeverDroppedAsBlank() {
        let tabFrame = CGRect(x: 0, y: 34, width: 1133, height: 863)
        // 5883 是你正看着的那一页（会被藏起来），另外两页在后台。
        let siblings = WindowPreviewService.tabSiblings(among: [
            (id: 5883, frame: tabFrame),
            (id: 8552, frame: tabFrame),
            (id: 9337, frame: tabFrame),
            (id: 4000, frame: CGRect(x: 200, y: 200, width: 280, height: 380))
        ])
        #expect(siblings == [5883, 8552, 9337])

        func tab(_ id: CGWindowID, variance: Double) -> WindowPreview {
            WindowPreview(
                id: id, title: "~/Desktop/temp", frame: tabFrame, image: nil,
                aspectRatio: 1133.0 / 863.0, scale: 2, contentVariance: variance, isStale: false
            )
        }
        let busy = tab(8552, variance: 46.6)
        let quiet = tab(9337, variance: 11.3)

        #expect(
            WindowPreviewService.droppingBlankWindows([busy, quiet], hidCurrentWindow: true, keeping: siblings)
                .map(\.id) == [8552, 9337]
        )
        // 没有标签关系的同一组数值，照旧过滤。
        #expect(
            WindowPreviewService.droppingBlankWindows([busy, quiet], hidCurrentWindow: true)
                .map(\.id) == [8552]
        )
    }

    /// 阈值必须落在实测出来的那道空档里。
    ///
    /// 8.5 是微信空壳窗的真实读数，25 是这台机器上内容最少的一扇真窗口。把阈值
    /// 挪出这段区间，要么放过空壳，要么开始吃掉正常窗口。
    @Test func theBlankThresholdSitsBetweenAShellAndTheDullestRealWindow() {
        #expect(WindowPreviewService.blankVarianceThreshold > 8.5)
        #expect(WindowPreviewService.blankVarianceThreshold < 25)
    }

    /// "问不出来"必须和"没有窗口"分开。
    ///
    /// The fallback in the application catalog keys off `nil`, and nothing else. Keying
    /// it off an empty result is what let the title filter silently disable the
    /// whole setting: the filtered list came back empty and every windowless app
    /// was handed straight back.
    @Test func anUnanswerableWindowListIsNotAnEmptyOne() {
        // 窗口服务在这台机器上一定答得上来，哪怕答案里一个进程都没有。
        #expect(WindowServerInspector.windowOwners() != nil)
    }

    /// 默认开启：`defaults.bool(forKey:)` 对没写过的键返回 false，正好是反的。
    @Test func appActivationDoesNotProbeOrReopenForAnExplicitWindowTarget() {
        let shouldReopen = AppRecord.shouldReopenAfterActivation(
            enabled: false,
            hasOnscreenWindow: { Issue.record("Unexpected window query"); return false },
            restoreMinimizedWindow: { Issue.record("Unexpected restore attempt"); return false }
        )
        #expect(!shouldReopen)
    }

    @Test func appActivationLeavesMinimizedWindowsAloneWhenAnotherWindowIsVisible() {
        let shouldReopen = AppRecord.shouldReopenAfterActivation(
            enabled: true,
            hasOnscreenWindow: { true },
            restoreMinimizedWindow: { Issue.record("Unexpected restore attempt"); return false }
        )
        #expect(!shouldReopen)
    }

    @Test(arguments: [true, false])
    func appActivationReopensOnlyWhenMinimizedRestoreFails(restored: Bool) {
        var attempts = 0
        let shouldReopen = AppRecord.shouldReopenAfterActivation(
            enabled: true,
            hasOnscreenWindow: { false },
            restoreMinimizedWindow: { attempts += 1; return restored }
        )
        #expect(attempts == 1)
        #expect(shouldReopen == !restored)
    }

    @Test func windowlessAppsAreHiddenByDefault() {
        let previous = OrbitPreferences.store.object(forKey: "hideWindowlessApps")
        OrbitPreferences.store.removeObject(forKey: "hideWindowlessApps")
        defer { OrbitPreferences.store.set(previous, forKey: "hideWindowlessApps") }

        #expect(OrbitPreferences.hideWindowlessApps)
    }

    /// 下拉里列出的每一种语言，CFBundle 都必须真的能解析到 bundle 里的
    /// `.lproj`。写错一个标签（`zh-Hant` 打成 `zh-TW`）不会报任何错，用户选了
    /// 之后界面纹丝不动，而且无从查起。
    @Test func everyOfferedLanguageResolvesToABundledLocalization() {
        for code in AppLanguage.supported {
            let resolved = Bundle.preferredLocalizations(
                from: Bundle.main.localizations,
                forPreferences: [code]
            ).first
            #expect(resolved == code, "\(code) 没有解析到自己的 .lproj，实际拿到 \(resolved ?? "nil")")
        }
    }

    /// 「系统设置 › 语言与地区 › 应用程序」写进来的是带地区的完整标签。直接比对
    /// 一个都对不上，下拉会显示成"跟随系统"，而实际上并不是。
    @Test func regionTaggedLanguagesFromSystemSettingsAreRecognised() {
        #expect(AppLanguage.normalize("zh-Hant") == "zh-Hant")
        #expect(AppLanguage.normalize("zh-Hant-TW") == "zh-Hant")
        #expect(AppLanguage.normalize("en-CA") == "en")
        // 只写了地区、没写书写系统的标签，以及挪威语的总称。
        #expect(AppLanguage.normalize("zh-TW") == "zh-Hant")
        #expect(AppLanguage.normalize("zh-HK") == "zh-Hant")
        #expect(AppLanguage.normalize("zh-CN") == "zh-Hans")
        #expect(AppLanguage.normalize("no") == "nb")
        #expect(AppLanguage.normalize(nil) == nil)
        // 没做的语言不该被硬凑到某个做了的上面去。
        #expect(AppLanguage.normalize("sv") == nil)
    }

    /// 排序只看 id 和 name，其余字段给个能过编译的值就行。
    private func listed(_ id: String, _ name: String, processIdentifier: pid_t = 0) -> AppRecord {
        AppRecord(
            id: id,
            name: name,
            icon: NSImage(size: NSSize(width: 1, height: 1)),
            bundleURL: nil,
            processIdentifier: processIdentifier
        )
    }

    /// 环上只放得下十二张卡，所以排序顺便决定了谁上得了环。按名字排再截断，
    /// 等于让首字母决定一个应用能不能被切换到。
    @Test func recentlyUsedAppsSortAheadOfEverythingElse() {
        let recent = ["com.c", "com.a"]
        let apps = [
            listed("com.z", "Zed"),
            listed("com.a", "Alpha"),
            listed("com.m", "Mid"),
            listed("com.c", "Charlie")
        ]

        let sorted = RunningAppCatalog.orderedByUse(apps) { recent.firstIndex(of: $0) }

        // 有记录的按记录的先后，没记录的跟在后面按名字。
        #expect(sorted.map(\.id) == ["com.c", "com.a", "com.m", "com.z"])
    }

    /// 一条记录都没有时——Orbit 刚装好的第一次唤出——顺序必须退回按名字，
    /// 而不是退回成传进来的那个随机顺序。
    @Test func anEmptyHistoryLeavesTheListAlphabetical() {
        let apps = [
            listed("com.z", "Zed"),
            listed("com.a", "Alpha"),
            listed("com.m", "Mid")
        ]

        let sorted = RunningAppCatalog.orderedByUse(apps) { _ in nil }

        #expect(sorted.map(\.name) == ["Alpha", "Mid", "Zed"])
    }

    @Test func alphabeticalArrangementKeepsThePreviousAppAsItsAnchor() {
        let recentlyUsed = [
            listed("com.previous", "Zulu"),
            listed("com.older-b", "Beta"),
            listed("com.older-a", "Alpha")
        ]

        let arranged = RunningAppCatalog.arranged(recentlyUsed, by: .alphabetical)

        #expect(arranged.map(\.id) == ["com.previous", "com.older-a", "com.older-b"])
    }

    @Test func openingBehaviorDefaultsToCancelAndKeepsQuickSwitchSelectable() {
        let defaults = OrbitPreferences.store
        let previous = defaults.object(forKey: "ringOpeningBehavior")
        defer {
            if let previous {
                defaults.set(previous, forKey: "ringOpeningBehavior")
            } else {
                defaults.removeObject(forKey: "ringOpeningBehavior")
            }
        }

        defaults.removeObject(forKey: "ringOpeningBehavior")
        #expect(OrbitPreferences.ringOpeningBehavior == .cancel)

        OrbitPreferences.ringOpeningBehavior = .quickSwitch
        #expect(OrbitPreferences.ringOpeningBehavior == .quickSwitch)
    }

    @Test func instantRingOpeningDefaultsToAnimatedAndPersists() {
        let defaults = OrbitPreferences.store
        let previous = defaults.object(forKey: "instantRingOpening")
        defer {
            if let previous {
                defaults.set(previous, forKey: "instantRingOpening")
            } else {
                defaults.removeObject(forKey: "instantRingOpening")
            }
        }

        defaults.removeObject(forKey: "instantRingOpening")
        #expect(!OrbitPreferences.instantRingOpening)

        OrbitPreferences.instantRingOpening = true
        #expect(OrbitPreferences.instantRingOpening)

        OrbitPreferences.instantRingOpening = false
        #expect(!OrbitPreferences.instantRingOpening)
    }

    /// If the current app has another actionable window, that window is the
    /// newest switch destination. It therefore owns the same first slot in
    /// both visual arrangement modes; cleanup never participates here.
    @Test func theCurrentAppsOtherWindowOwnsTheTwelveOClockTarget() {
        let current = listed("com.current", "Zulu", processIdentifier: 42)
        let ranked = [
            listed("com.previous", "Previous", processIdentifier: 99),
            listed("com.older", "Alpha", processIdentifier: 100)
        ]

        let recent = RunningAppCatalog.switchTargets(
            rankedApps: ranked,
            currentApp: current,
            limit: 3,
            order: .recent
        )
        let alphabetical = RunningAppCatalog.switchTargets(
            rankedApps: ranked,
            currentApp: current,
            limit: 3,
            order: .alphabetical
        )

        #expect(recent.map(\.id) == ["com.current", "com.previous", "com.older"])
        #expect(alphabetical.map(\.id) == ["com.current", "com.older", "com.previous"])
    }

    /// 预选一个不在环上的应用，会让中心显示确认态、松手却什么也切不过去。
    @Test func preselectingAnAppThatIsNotOnTheRingSelectsNothing() {
        let model = OrbitRingViewModel(
            apps: [listed("com.a", "Alpha")],
            showsPreview: false,
            preselecting: "com.not.here"
        )

        #expect(model.selectedID == nil)
        #expect(model.centerMode == .cancel)
    }

    @Test func previousAppAlwaysOccupiesTheTwelveOClockAnchor() {
        let apps = [listed("com.previous", "Previous"), listed("com.older", "Older")]
        let withoutPreview = OrbitRingViewModel(apps: apps, showsPreview: false)
        let withPreview = OrbitRingViewModel(apps: apps, showsPreview: true)

        #expect(abs(withoutPreview.angle(for: 0) + .pi / 2) < 0.000_001)
        #expect(abs(withPreview.angle(for: 0) + .pi / 2) < 0.000_001)
        #expect(withoutPreview.angle(for: 1) < withoutPreview.angle(for: 0))
        #expect(withPreview.angle(for: 1) < withPreview.angle(for: 0))
    }

    @Test func eitherArrowEntersANeutralRingAtThePreviousApp() {
        withOrbitCard(shown: true) {
            let apps = [
                listed("com.previous", "Previous"),
                listed("com.older", "Older"),
                AppRecord.orbitCard
            ]
            let movingForward = OrbitRingViewModel(apps: apps, showsPreview: false)
            let movingBackward = OrbitRingViewModel(apps: apps, showsPreview: false)

            movingForward.moveSelection(step: 1)
            movingBackward.moveSelection(step: -1)

            #expect(movingForward.selectedID == "com.previous")
            #expect(movingBackward.selectedID == "com.previous")
        }
    }

    /// Orbit 自己那张卡是清理入口，不是切换目标 —— 确认它只会关掉圆环。所以
    /// 方向键进入一个空选的环时要跳过它，而这正是快速切换预选时用的同一条规则：
    /// 两边不一致的话，同样是松开触发键，结果会取决于高亮是谁放上去的。
    @Test func neutralEntrySkipsTheOrbitCardTheWayQuickSwitchDoes() {
        withOrbitCard(shown: true) {
            let withRealTarget = OrbitRingViewModel(
                apps: [AppRecord.orbitCard, listed("com.previous", "Previous")],
                showsPreview: false
            )
            #expect(withRealTarget.entryCardID == "com.previous")
            withRealTarget.moveSelection(step: 1)
            #expect(withRealTarget.selectedID == "com.previous")

            // 环上只剩 Orbit 一张卡时没有别的可落，仍然要有个确定的答案。
            let orbitOnly = OrbitRingViewModel(apps: [AppRecord.orbitCard], showsPreview: false)
            #expect(orbitOnly.entryCardID == AppRecord.orbitCard.id)
        }
    }

    @Test func currentAppWindowTargetCanConfirmBeforePreviewCaptureFinishes() {
        let current = listed("com.current", "Current", processIdentifier: 42)
        let target = WindowTarget(
            id: 200,
            title: "Previous Chrome window",
            frame: CGRect(x: 20, y: 20, width: 1200, height: 800)
        )
        let model = OrbitRingViewModel(
            apps: [current],
            showsPreview: false,
            currentWindow: CurrentWindow(processIdentifier: 42, id: 100),
            recentCurrentAppWindowIDs: [100, 200],
            preferredCurrentAppWindow: target
        )
        var activatedWindow: WindowTarget?
        model.onActivate = { _, window in activatedWindow = window }

        #expect(model.selectedID == nil)
        #expect(model.centerMode == .cancel)
        model.moveSelection(step: 1)
        model.triggerReleased()

        #expect(activatedWindow == target)
    }

    /// 松手往往赶在缩略图截完之前，而「切到哪扇窗」根本不需要缩略图 —— 窗口号、
    /// 标题和位置窗口服务同步就能给。以前只有「你此刻就在的那个应用」备了这条同步
    /// 答案，别的应用一律答 nil，于是切到 Chrome 时退化成普通的应用激活：应用到了
    /// 前面，却停在它自己记得的那扇窗上，而不是你选的那扇。
    @Test func anotherAppsWindowTargetIsKnownBeforeAnyThumbnailExists() {
        let chromeWindow = WindowTarget(
            id: 300,
            title: "The window you picked",
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )
        var asked: (pid_t, CGWindowID?, [CGWindowID])?

        let target = OrbitRingViewModel.windowTargetWithoutCapture(
            for: listed("com.browser", "Chrome", processIdentifier: 77),
            currentWindow: CurrentWindow(processIdentifier: 42, id: 100),
            preferredCurrentAppWindow: WindowTarget(id: 200, title: "Other app", frame: .zero),
            recentWindowIDs: [300, 400],
            lookup: { pid, excluded, preferred in
                asked = (pid, excluded, preferred)
                return chromeWindow
            }
        )

        #expect(target == chromeWindow)
        #expect(asked?.0 == 77)
        // 别的应用没有「你正看着的那一扇」要躲开：它的每一扇窗都是合法目的地。
        #expect(asked?.1 == nil)
        #expect(asked?.2 == [300, 400])
    }

    /// 而你此刻就在的那个应用继续用唤出瞬间算好的那条答案 —— 那时 Orbit 的面板还
    /// 没进窗口表，「你正看着哪一扇」才问得出来，现在再算已经晚了。
    @Test func theCurrentAppKeepsTheTargetComputedWhenTheRingOpened() {
        let precomputed = WindowTarget(id: 200, title: "Previous sibling", frame: .zero)
        var lookupRan = false

        let target = OrbitRingViewModel.windowTargetWithoutCapture(
            for: listed("com.current", "Current", processIdentifier: 42),
            currentWindow: CurrentWindow(processIdentifier: 42, id: 100),
            preferredCurrentAppWindow: precomputed,
            recentWindowIDs: [100, 200],
            lookup: { _, _, _ in
                lookupRan = true
                return WindowTarget(id: 999, title: "Recomputed", frame: .zero)
            }
        )

        #expect(target == precomputed)
        #expect(!lookupRan)
    }

    @Test func dismissalExplicitlyRestoresTheCancelState() {
        let model = OrbitRingViewModel(
            apps: [listed("com.a", "Alpha")],
            showsPreview: false,
            preselecting: "com.a"
        )

        #expect(model.centerMode == .confirm)
        model.resetForDismissal()

        #expect(model.selectedID == nil)
        #expect(model.selectedWindowIndex == 0)
        #expect(model.centerMode == .cancel)
    }

    /// 按 Esc 之后环还要收 0.2 秒才撤。这期间松开触发键、按回车、点中心，都不能
    /// 把刚取消掉的那个应用切过去，也不能再触发一次取消。
    @Test func nothingActsOnTheRingWhileItCollapses() {
        let model = OrbitRingViewModel(
            apps: [listed("com.a", "Alpha"), listed("com.b", "Beta")],
            showsPreview: false,
            preselecting: "com.a"
        )
        var activated = false
        var cancels = 0
        model.onActivate = { _, _ in activated = true }
        model.onCancel = { cancels += 1 }

        model.beginCollapse()
        model.triggerReleased()
        model.confirmSelection()
        model.confirmFromHub()
        model.cancel()
        model.moveSelection(step: 1)

        #expect(!activated)
        #expect(cancels == 0)
        #expect(model.selectedID == "com.a")
    }

    /// 拖着卡片时松开触发键：那次松开要被记住，卡片一放下环就关，而且不切换。
    /// 以前这次松开直接丢了，环停在屏幕上，只能点中心关掉。
    @Test func releasingTheTriggerMidDragClosesTheRingOnceTheCardIsDropped() {
        let alpha = listed("com.a", "Alpha")
        let model = OrbitRingViewModel(apps: [alpha, listed("com.b", "Beta")], showsPreview: false)
        var activated = false
        var didCancel = false
        model.onActivate = { _, _ in activated = true }
        model.onCancel = { didCancel = true }

        model.beginAppDrag(alpha)
        model.updateAppDrag(alpha, offset: CGSize(width: 20, height: 0), overCenter: false)
        model.triggerReleased()
        #expect(!didCancel)

        model.finishAppDrag(alpha)
        #expect(didCancel)
        #expect(!activated)
    }

    /// 正在消散的卡片不能再被选中：松手会把一个正在退出的应用重新拉起来。
    @Test func departingCardsCannotBeSelected() {
        let model = OrbitRingViewModel(
            apps: [listed("com.a", "Alpha"), listed("com.b", "Beta"), listed("com.c", "Gamma")],
            showsPreview: false
        )
        model.beginDeparture(of: ["com.a"])

        // 从空选中进来，跳过第一张。
        model.moveSelection(step: 1)
        #expect(model.selectedID == "com.b")

        // 往回走，绕过它。
        model.moveSelection(step: -1)
        #expect(model.selectedID == "com.c")

        model.select(number: "1")
        #expect(model.selectedID == "com.c")

        model.select(model.apps[0])
        #expect(model.selectedID == "com.c")
    }

    /// 同一个应用开了两个实例，环上只给一张卡，留排在前面的那个。
    @Test func twoInstancesOfOneAppGetOneCard() {
        let targets = RunningAppCatalog.switchTargets(
            rankedApps: [
                listed("com.a", "Alpha", processIdentifier: 10),
                listed("com.b", "Beta"),
                listed("com.a", "Alpha", processIdentifier: 11)
            ],
            currentApp: nil,
            limit: 12,
            order: .recent
        )
        #expect(targets.map(\.id) == ["com.a", "com.b"])
        #expect(targets.first?.processIdentifier == 10)
    }

    @Test func orbitCardCanBeShownOrHiddenFromTheRing() {
        withOrbitCard(shown: true) {
            let shown = OrbitRingViewModel(apps: [.orbitCard], showsPreview: false)
            #expect(shown.apps.contains(where: { $0.isOrbit }))
        }

        withOrbitCard(shown: false) {
            let hidden = OrbitRingViewModel(apps: [.orbitCard], showsPreview: false)
            #expect(!hidden.apps.contains(where: { $0.isOrbit }))
        }
    }

    @Test func orbitCleanupKeepsRingOpenUntilTriggerRelease() {
        withOrbitCard(shown: true) {
            let model = OrbitRingViewModel(apps: [.orbitCard], showsPreview: false)
            var didCancel = false
            model.onCancel = { didCancel = true }

            model.beginAppDrag(.orbitCard)
            model.updateAppDrag(.orbitCard, offset: .zero, overCenter: true)
            model.finishAppDrag(.orbitCard)

            #expect(!didCancel)

            model.triggerReleased()
            #expect(didCancel)
        }
    }

    @Test func firstLetterFoldsAccentsAndNonLatinNames() {
        func app(named name: String) -> AppRecord {
            AppRecord(
                id: name,
                name: name,
                icon: NSImage(size: NSSize(width: 1, height: 1)),
                bundleURL: nil,
                processIdentifier: getpid()
            )
        }

        #expect(app(named: "Safari").letterShortcut == "S")
        #expect(app(named: "  Éditeur").letterShortcut == "E")
        #expect(app(named: "微信").letterShortcut == "W")
        #expect(app(named: "123").letterShortcut == nil)
        #expect(app(named: "   ").letterShortcut == nil)
    }

    @Test func releasingWithoutSelectionCancels() {
        let model = OrbitRingViewModel(apps: [])
        var didCancel = false
        model.onCancel = { didCancel = true }

        model.triggerReleased()

        #expect(didCancel)
    }

    @Test func triggerReleaseDoesNotDismissDuringFileDrop() {
        let model = OrbitRingViewModel(apps: [])
        var didCancel = false
        model.onCancel = { didCancel = true }

        model.setFileDragTargeted(true)
        model.triggerReleased()

        #expect(model.centerMode == .share)
        #expect(!didCancel)

        // Do not leave the hold timer running after the test.
        model.setFileDragTargeted(false)
    }

    @Test func triggerReleaseAfterFileDropExitDismissesAfterReset() async throws {
        let model = OrbitRingViewModel(apps: [])
        var didCancel = false
        model.onCancel = { didCancel = true }

        model.setFileDragTargeted(true)
        model.triggerReleased()
        #expect(!didCancel)

        model.setFileDragTargeted(false)
        #expect(try await eventually { didCancel })
    }

    /// 悬停到黑洞出现、再把文件拖走而不放手，环必须还能关掉。
    ///
    /// The exit path used to bail out whenever the trash was armed, so
    /// `fileDropPhase` stayed on `.trashReady` forever. Both `cancel()` and
    /// `triggerReleased()` require `.resting`, which left the ring floating over
    /// everything with Escape, the trigger key and the hub all inert.
    @Test func draggingFilesAwayAfterTheTrashArmsStillLetsTheRingClose() async throws {
        let model = OrbitRingViewModel(apps: [])
        var didCancel = false
        model.onCancel = { didCancel = true }

        model.setFileDragTargeted(true)
        #expect(try await eventually { model.centerMode == .trash })

        // 文件离开了窗口，但用户并没有放手 —— 不会有 drop 回调来收拾状态。
        model.setFileDragTargeted(false)
        #expect(try await eventually { model.fileDropPhase == .resting })
        #expect(model.centerMode == .cancel)

        model.triggerReleased()
        #expect(didCancel)
    }

    /// 文件已经松手、URL 还在读的时候按 Escape，环不能说走就走。
    ///
    /// Dismissing releases the view model, and the completion handler that
    /// finishes the drop holds it weakly — so a cancel landing inside that
    /// window used to make an accepted AirDrop or Trash move disappear without
    /// a trace. The cancel is recorded and applied once the drop settles.
    @Test func cancellingMidDropWaitsForTheDropToSettle() async throws {
        let model = OrbitRingViewModel(apps: [])
        var didCancel = false
        model.onCancel = { didCancel = true }

        _ = model.handleFileDrop([])
        #expect(model.fileDropPhase == .processing)

        model.cancel()
        #expect(!didCancel)

        #expect(try await eventually { didCancel })
        #expect(model.fileDropPhase == .resting)
    }

    /// 同一个窗口里点中心也不能切走 —— 切换会关闭环，代价和取消一样。
    @Test func theHubDoesNotSwitchAppsWhileADropIsCompleting() async throws {
        let model = OrbitRingViewModel(apps: [listed("com.a", "Alpha")])
        var activated: AppRecord?
        model.onActivate = { app, _ in activated = app }
        model.select(model.apps[0])

        _ = model.handleFileDrop([])
        model.confirmFromHub()
        #expect(activated == nil)

        #expect(try await eventually { model.fileDropPhase == .resting })
        model.confirmFromHub()
        #expect(activated?.id == "com.a")
    }

    /// 扔不进废纸篓的文件必须说出来。
    ///
    /// `trashItem` used to be called with `try?`, so a locked file, a volume
    /// with no Trash, or a path that no longer exists ended exactly like a
    /// success: the ring closed and the file stayed put.
    @Test func aFailedTrashIsReportedOnTheHub() async throws {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbit-not-a-real-file-\(UUID().uuidString)")
        let provider = NSItemProvider(
            item: missing.dataRepresentation as NSData,
            typeIdentifier: UTType.fileURL.identifier
        )

        let model = OrbitRingViewModel(apps: [])
        var didCancel = false
        model.onCancel = { didCancel = true }

        model.fileTrashReady = true
        _ = model.handleFileDrop([provider])

        #expect(try await eventually { model.fileDropFailed })
        #expect(model.centerMode == .failed)
        #expect(!didCancel)
    }

    /// 卡片之间的错开有总上限：满环的最后一张不会比短环晚太多才起飞。
    @Test func deployStaggerIsCappedForAFullRing() {
        #expect(OrbitPreferences.deployDelay(forCard: 0, of: 12) == 0)
        #expect(OrbitPreferences.deployDelay(forCard: 0, of: 1) == 0)
        #expect(OrbitPreferences.deployDelay(forCard: 11, of: 12) <= OrbitPreferences.deployStaggerTotal + 0.000_001)
        // 卡片少的时候按每张的步长走，不把总时长摊开。
        #expect(abs(OrbitPreferences.deployDelay(forCard: 2, of: 3) - OrbitPreferences.deployStaggerStep * 2) < 0.000_001)
    }

    /// 颜色按存下的字节缓存：改了颜色，下一次读到的必须是新的。
    @Test func cachedAccentColorFollowsAChange() {
        let store = OrbitPreferences.store
        let previous = store.object(forKey: "accentColor")
        defer {
            if let previous {
                store.set(previous, forKey: "accentColor")
            } else {
                store.removeObject(forKey: "accentColor")
            }
        }

        func red(_ color: Color) -> CGFloat {
            NSColor(color).usingColorSpace(.sRGB)?.redComponent ?? -1
        }

        OrbitPreferences.accentColor = Color(red: 1, green: 0, blue: 0)
        #expect(abs(red(OrbitPreferences.accentColor) - 1) < 0.01)
        #expect(abs(red(OrbitPreferences.accentColor) - 1) < 0.01)

        OrbitPreferences.accentColor = Color(red: 0, green: 0, blue: 1)
        #expect(abs(red(OrbitPreferences.accentColor)) < 0.01)
    }

    /// 卡片比较时不看回调：回调每次重画都是新建的，只要卡片自己的输入没变，
    /// SwiftUI 就该跳过它。
    @Test func cardsCompareByTheirInputsNotTheirCallbacks() {
        func card(selected: Bool) -> OrbitAppCard {
            OrbitAppCard(
                app: listed("com.a", "Alpha"),
                cardNumber: 1,
                depthIndex: 0,
                depthCount: 3,
                angle: -.pi / 2,
                isSelected: selected,
                isDragging: false,
                isVanishing: false,
                dragOffset: .zero,
                onSelect: {},
                onHoverSelect: {},
                onDragChanged: { _ in },
                onDragEnded: {}
            )
        }

        #expect(card(selected: false) == card(selected: false))
        #expect(card(selected: false) != card(selected: true))
    }

    /// 旧键搬到新键、修饰键拼写跟着翻译；新键已经有值时不覆盖；不再读的键被清掉。
    @Test func storedPreferencesMigrateOnceAndDropRetiredKeys() {
        let store = OrbitPreferences.store
        let keys = ["triggerModifier", "summonKey", "cardSize", "cardScale", "clearSelectionModifier"]
            + OrbitPreferences.retiredKeys
        let saved = keys.map { store.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value {
                    store.set(value, forKey: key)
                } else {
                    store.removeObject(forKey: key)
                }
            }
        }

        store.removeObject(forKey: "summonKey")
        store.set("option", forKey: "triggerModifier")
        store.set("small", forKey: "cardSize")
        store.set("large", forKey: "cardScale")
        store.set("disabled", forKey: "clearSelectionModifier")
        for key in OrbitPreferences.retiredKeys {
            store.set(true, forKey: key)
        }

        OrbitPreferences.migrateStoredPreferences()

        #expect(store.string(forKey: "summonKey") == "alternate")
        #expect(store.object(forKey: "triggerModifier") == nil)
        // 新键已经有值：旧值不能盖回去，但旧键照样删掉。
        #expect(store.string(forKey: "cardScale") == "large")
        #expect(store.object(forKey: "cardSize") == nil)
        #expect(store.string(forKey: "clearSelectionModifier") == "none")
        for key in OrbitPreferences.retiredKeys {
            #expect(store.object(forKey: key) == nil)
        }
    }

    /// 触发键设成 `.none` 会让环再也唤不出来，所以它连存都不该存得住。
    @Test func summonKeyAlwaysHasAValue() {
        let previous = OrbitPreferences.store.object(forKey: "summonKey")
        defer { OrbitPreferences.store.set(previous, forKey: "summonKey") }

        OrbitPreferences.store.set(ShortcutKey.none.rawValue, forKey: "summonKey")

        #expect(OrbitPreferences.summonKey != .none)
        #expect(!ShortcutKey.usableForSummon.contains(.none))

        OrbitPreferences.summonKey = .none
        #expect(
            OrbitPreferences.store.string(forKey: "summonKey") == ShortcutKey.alternate.rawValue
        )
    }

    /// 中心区域的每个状态都必须各画各的，而且画得出来。
    ///
    /// A symbol name SwiftUI cannot resolve fails silently — the hub just renders
    /// empty — and two modes sharing one glyph is how "quit this app" and "throw
    /// these files away" came to look identical.
    @Test func everyCenterModeHasItsOwnResolvableIcon() {
        var seen: Set<String> = []
        for mode in OrbitCenterMode.allCases {
            let name = mode.iconName
            #expect(
                NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil,
                "\(mode) 用了一个不存在的 SF Symbol: \(name)"
            )
            #expect(seen.insert(name).inserted, "\(mode) 和别的模式共用了图标 \(name)")
        }
    }

    @Test func selectionDoesNotActivateUntilConfirmed() {
        let app = AppRecord(
            id: "test.orbit.app",
            name: "Test App",
            icon: NSImage(size: NSSize(width: 32, height: 32)),
            bundleURL: nil,
            processIdentifier: getpid()
        )
        let model = OrbitRingViewModel(apps: [app])
        var didActivate = false
        model.onActivate = { _, _ in didActivate = true }

        model.select(app)
        #expect(!didActivate)

        model.triggerReleased()
        #expect(didActivate)
    }

    @Test func keyboardNavigationSelectsWithoutActivating() {
        let first = AppRecord(
            id: "test.orbit.first",
            name: "First App",
            icon: NSImage(size: NSSize(width: 32, height: 32)),
            bundleURL: nil,
            processIdentifier: getpid()
        )
        let second = AppRecord(
            id: "test.orbit.second",
            name: "Second App",
            icon: NSImage(size: NSSize(width: 32, height: 32)),
            bundleURL: nil,
            processIdentifier: getpid()
        )
        let model = OrbitRingViewModel(apps: [first, second])
        var didActivate = false
        model.onActivate = { _, _ in didActivate = true }

        model.handle(.next, value: nil)
        #expect(model.selectedID == first.id)
        #expect(!didActivate)

        model.handle(.next, value: nil)
        #expect(model.selectedID == second.id)
        #expect(!didActivate)

        model.handle(.activate, value: nil)
        #expect(didActivate)
    }

    @Test func deselectingLetsTheTriggerDismissWithoutActivating() {
        let app = AppRecord(
            id: "test.orbit.app",
            name: "Test App",
            icon: NSImage(size: NSSize(width: 32, height: 32)),
            bundleURL: nil,
            processIdentifier: getpid()
        )
        let model = OrbitRingViewModel(apps: [app])
        var didActivate = false
        var didCancel = false
        model.onActivate = { _, _ in didActivate = true }
        model.onCancel = { didCancel = true }

        model.select(app)
        #expect(model.selectedID == app.id)

        model.handle(.deselect, value: nil)
        #expect(model.selectedID == nil)

        model.triggerReleased()
        #expect(!didActivate)
        #expect(didCancel)
    }

    @Test func arrowingAfterDeselectResumesWhereItLeftOff() {
        withShortcutSettings(numbers: true) {
            let apps = ["Safari", "Xcode", "Terminal", "Notes"].enumerated().map { index, name in
                AppRecord(
                    id: "test.orbit.\(index)",
                    name: name,
                    icon: NSImage(size: NSSize(width: 32, height: 32)),
                    bundleURL: nil,
                    processIdentifier: getpid()
                )
            }
            let model = OrbitRingViewModel(apps: apps)

            model.handle(.number, value: "3")
            #expect(model.selectedID == apps[2].id)

            model.handle(.deselect, value: nil)
            #expect(model.selectedID == nil)

            // Back to the third card, not the first.
            model.handle(.next, value: nil)
            #expect(model.selectedID == apps[2].id)

            // And from there it keeps moving normally.
            model.handle(.next, value: nil)
            #expect(model.selectedID == apps[3].id)
        }
    }

    @Test func deselectTwiceStillResumesFromTheLatestPosition() {
        withShortcutSettings(numbers: true) {
            let apps = ["Safari", "Xcode", "Terminal"].enumerated().map { index, name in
                AppRecord(
                    id: "test.orbit.\(index)",
                    name: name,
                    icon: NSImage(size: NSSize(width: 32, height: 32)),
                    bundleURL: nil,
                    processIdentifier: getpid()
                )
            }
            let model = OrbitRingViewModel(apps: apps)

            model.handle(.number, value: "2")
            model.handle(.deselect, value: nil)
            model.handle(.next, value: nil)
            #expect(model.selectedID == apps[1].id)

            model.handle(.next, value: nil)
            model.handle(.deselect, value: nil)
            model.handle(.previous, value: nil)
            #expect(model.selectedID == apps[2].id)
        }
    }

    @Test func numberAndLetterCommandsSelectExpectedCards() {
        withShortcutSettings(letters: true, numbers: true) {
            let apps = ["Safari", "Xcode", "Terminal"].enumerated().map { index, name in
                AppRecord(
                    id: "test.orbit.\(index)",
                    name: name,
                    icon: NSImage(size: NSSize(width: 32, height: 32)),
                    bundleURL: nil,
                    processIdentifier: getpid()
                )
            }
            let model = OrbitRingViewModel(apps: apps)

            model.handle(.number, value: "2")
            #expect(model.selectedID == apps[1].id)

            model.handle(.letter, value: "t")
            #expect(model.selectedID == apps[2].id)
        }
    }

    @Test func optionalShortcutsStayDisabledByDefault() {
        withShortcutSettings {
            let apps = ["Safari", "Xcode"].enumerated().map { index, name in
                AppRecord(
                    id: "test.orbit.\(index)",
                    name: name,
                    icon: NSImage(size: NSSize(width: 32, height: 32)),
                    bundleURL: nil,
                    processIdentifier: getpid()
                )
            }
            let model = OrbitRingViewModel(apps: apps)

            model.handle(.number, value: "2")
            model.handle(.letter, value: "x")

            #expect(model.selectedID == nil)
        }
    }

    // MARK: - 窗口重定位（focus 的匹配逻辑）

    /// ScreenCaptureKit 和 Accessibility 对同一个窗口报的标题格式不同 ——
    /// Chrome 实测：SC 报 `PV UV 数据处理`，AX 报
    /// `PV UV 数据处理 - Google Chrome - YC (AI Profile)`。
    /// 匹配必须双向前缀，否则浏览器窗口永远对不上。
    @Test func windowTitlesAgreeAcrossFrameworkFormats() {
        // Chrome 真实标题对：AX 比 SC 长
        #expect(WindowPreviewService.titles(
            "PV UV 数据处理 - Google Chrome - YC (AI Profile)",
            agreeWith: "PV UV 数据处理"
        ))
        // 反方向：SC 比 AX 长（有些应用 AX 报短标题）
        #expect(WindowPreviewService.titles(
            "Notes",
            agreeWith: "Notes — All iCloud"
        ))
        // 严格相等自然算
        #expect(WindowPreviewService.titles("Terminal", agreeWith: "Terminal"))
        // 无前缀关系不算
        #expect(!WindowPreviewService.titles("Settings", agreeWith: "PV UV 数据处理"))
        // 中途不同只有共同前缀，也不算
        #expect(!WindowPreviewService.titles("Report v1", agreeWith: "Report v2"))
    }

    /// 空标题谁也不匹配：无标题窗口靠 frame 兜底，绝不能靠「空==空」误配。
    @Test func emptyWindowTitlesNeverAgree() {
        #expect(!WindowPreviewService.titles("", agreeWith: ""))
        #expect(!WindowPreviewService.titles("", agreeWith: "Safari"))
        #expect(!WindowPreviewService.titles("Safari", agreeWith: ""))
        #expect(!WindowPreviewService.titles(nil, agreeWith: "Safari"))
    }

    /// SC 和 AX 报同一个窗口的 frame 允许 2pt 舍入差；再大就是另一扇窗。
    @Test func windowFrameMatchingToleratesRounding() {
        let base = CGRect(x: 100, y: 200, width: 800, height: 600)
        #expect(base.matches(base))
        #expect(base.matches(CGRect(x: 102, y: 198, width: 798, height: 602)))
        #expect(!base.matches(CGRect(x: 103, y: 200, width: 800, height: 600)))
        #expect(!base.matches(CGRect(x: 100, y: 200, width: 800, height: 597)))
        // 位置相同、尺寸不同 = 不同窗口（同 app 常见同位置层叠）
        #expect(!base.matches(CGRect(x: 100, y: 200, width: 400, height: 300)))
    }

    /// 标题要嵌进 AppleScript 字符串字面量，引号和反斜杠必须转义 ——
    /// 网页标题里出现引号是常态，不转义就是脚本注入。
    @Test func appleScriptTitleEscaping() {
        #expect(ScriptedWindowFocus.escaped(#"He said "hi""#) == #"He said \"hi\""#)
        #expect(ScriptedWindowFocus.escaped(#"C:\path"#) == #"C:\\path"#)
        // 反斜杠先转义，再转义引号：\" → \\\"
        #expect(ScriptedWindowFocus.escaped(#"\""#) == #"\\\""#)
        #expect(ScriptedWindowFocus.escaped("普通标题") == "普通标题")
    }

    // MARK: - 你此刻就在的那个应用

    /// 当前应用的卡只有一个用途：切到它**别的**窗口。只有一扇窗时那张卡只会
    /// 把你送回原地，不给；有多扇时必须给，否则那些窗口一个都够不着。
    @Test func theAppYouAreInGetsACardOnlyWhenItHasOtherWindows() {
        #expect(RunningAppCatalog.currentAppDeservesCard(42, windowCounts: [42: 3]))
        #expect(RunningAppCatalog.currentAppDeservesCard(42, windowCounts: [42: 2]))
        // 只有一扇 = 就是你正看着的那扇
        #expect(!RunningAppCatalog.currentAppDeservesCard(42, windowCounts: [42: 1]))
        #expect(!RunningAppCatalog.currentAppDeservesCard(42, windowCounts: [42: 0]))
        #expect(!RunningAppCatalog.currentAppDeservesCard(42, windowCounts: [:]))
        // 窗口服务没作答时保持旧行为：不给卡
        #expect(!RunningAppCatalog.currentAppDeservesCard(42, windowCounts: nil))
        #expect(!RunningAppCatalog.currentAppDeservesCard(nil, windowCounts: [42: 3]))
    }

    @Test func windowHistoryMakesThePreviouslyViewedSiblingMostRecent() {
        var history = WindowActivationHistory(perAppLimit: 3)

        history.record(100, for: "com.browser")
        history.record(200, for: "com.browser")
        history.record(300, for: "com.browser")
        history.record(200, for: "com.browser")

        #expect(history.recentWindowIDs(for: "com.browser") == [200, 300, 100])
        #expect(history.recentWindowIDs(for: "com.other").isEmpty)
    }

    @Test func alternateWindowUsesWindowMRUAndNeverReturnsTheCurrentWindow() {
        func window(_ id: Int, _ title: String, isOnScreen: Bool = true) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: 42,
                kCGWindowNumber as String: id,
                kCGWindowName as String: title,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: isOnScreen,
                kCGWindowBounds as String: [
                    "X": 0,
                    "Y": 0,
                    "Width": 1200,
                    "Height": 800
                ]
            ]
        }

        let target = WindowServerInspector.mostRecentOtherWindow(
            in: [window(100, "Current"), window(300, "Older"), window(200, "Previous")],
            ownedBy: 42,
            excluding: 100,
            preferredIDs: [100, 200, 300],
            requiringTitle: true
        )

        #expect(target?.id == 200)
        #expect(target?.title == "Previous")

        let unavailableWithoutTitles = WindowServerInspector.mostRecentOtherWindow(
            in: [window(100, "", isOnScreen: true), window(200, "", isOnScreen: false)],
            ownedBy: 42,
            excluding: 100,
            preferredIDs: [100, 200],
            requiringTitle: false
        )
        #expect(unavailableWithoutTitles == nil)

        // 换一个应用来问的时候没有「正看着的那一扇」要躲开，最近用过的那一扇就是
        // 答案 —— 包括它在别的应用里会被当作当前窗口排除掉的那一号。
        let inAnotherApp = WindowServerInspector.mostRecentOtherWindow(
            in: [window(100, "First"), window(200, "Second")],
            ownedBy: 42,
            excluding: nil,
            preferredIDs: [100],
            requiringTitle: true
        )
        #expect(inAnotherApp?.id == 100)
    }

    /// 松手太快时的同步落点，也不能落到空壳窗上。
    ///
    /// 这一层只看得见层级、标题、尺寸和 alpha，而微信那扇 280x380 的空壳四样
    /// 全齐 —— 它和主窗连标题都一样叫 "WeChat"。主窗被当作当前窗排除之后，它
    /// 就成了唯一的候选，于是"切到微信"变成 raise 一扇什么都没画的窗。
    ///
    /// Only the capture path can tell the two apart, so what it measured has to
    /// reach this decision. `preferredIDs` deliberately ranks the shell first
    /// here: MRU order must not be able to resurrect a window that was already
    /// ruled out.
    @Test func aWindowMeasuredAsBlankIsNeverTheSynchronousReleaseTarget() {
        func window(_ id: Int, width: CGFloat, height: CGFloat) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: 7,
                kCGWindowNumber as String: id,
                kCGWindowName as String: "WeChat",
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowIsOnscreen as String: true,
                kCGWindowBounds as String: [
                    "X": 0, "Y": 0, "Width": width, "Height": height,
                ]
            ]
        }

        let main = window(997, width: 1196, height: 904)
        let shell = window(989, width: 280, height: 380)

        // 没有像素知识时，这一层分不出来，空壳照样会被选中。
        #expect(
            WindowServerInspector.mostRecentOtherWindow(
                in: [main, shell],
                ownedBy: 7,
                excluding: 997,
                preferredIDs: [989],
                requiringTitle: true
            )?.id == 989
        )

        // 截图那边测过一次之后，它就出局了 —— 这里没有别的窗口可退，答案是"没有"。
        #expect(
            WindowServerInspector.mostRecentOtherWindow(
                in: [main, shell],
                ownedBy: 7,
                excluding: 997,
                preferredIDs: [989],
                requiringTitle: true,
                knownBlank: [989]
            ) == nil
        )

        // 主窗没被排除时，空壳出局只是把答案让回给它。
        #expect(
            WindowServerInspector.mostRecentOtherWindow(
                in: [main, shell],
                ownedBy: 7,
                excluding: nil,
                preferredIDs: [989],
                requiringTitle: true,
                knownBlank: [989]
            )?.id == 997
        )
    }

    /// 每一级切换报的都只是「请求被接受了」：AX 的 raise 对一扇它根本没去成的窗
    /// 照样报成功，Chromium 的 `set index` 原地重排一下也报成功。回头问一次窗口
    /// 服务，是唯一能分辨「你到了」和「应用到了前面但停在别的窗上」的办法。
    @Test func aSwitchOnlyCountsAsLandedWhenTheTargetIsTheFrontWindow() {
        let size = OrbitPreferences.minimumRealWindowSize
        func window(id: Int, title: String?) -> [String: Any] {
            var value: [String: Any] = [
                kCGWindowOwnerPID as String: 42,
                kCGWindowNumber as String: id,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: [
                    "X": 0,
                    "Y": 0,
                    "Width": size.width + 1,
                    "Height": size.height + 1
                ]
            ]
            if let title { value[kCGWindowName as String] = title }
            return value
        }

        // 切对了：目标就是最前的那扇。
        #expect(
            WindowServerInspector.switchLanded(
                in: [window(id: 200, title: "Picked"), window(id: 100, title: "Old")],
                on: 200,
                ownedBy: 42,
                requiringTitle: true
            )
        )
        // 应用到了前面，却停在它自己记得的那扇窗上 —— 正是要认出来的那个失败。
        #expect(
            !WindowServerInspector.switchLanded(
                in: [window(id: 100, title: "Old"), window(id: 200, title: "Picked")],
                on: 200,
                ownedBy: 42,
                requiringTitle: true
            )
        )
        // 目标在别的 Space 上，压根不在这份表里。
        #expect(
            !WindowServerInspector.switchLanded(
                in: [window(id: 100, title: "Old")],
                on: 200,
                ownedBy: 42,
                requiringTitle: true
            )
        )

        // 没有屏幕录制权限时标题一律读不到，而 Chromium 的全屏窗会把无标题的容器
        // 面排在页面前头。严判会把每一次正确的切换都判成失败，然后把整条降级链再
        // 跑一遍；退到「目标露面了没有」这个问得出来的问题。
        let untitled = [window(id: 804, title: nil), window(id: 735, title: nil)]
        #expect(
            WindowServerInspector.switchLanded(
                in: untitled,
                on: 735,
                ownedBy: 42,
                requiringTitle: false
            )
        )
        #expect(
            !WindowServerInspector.switchLanded(
                in: untitled,
                on: 999,
                ownedBy: 42,
                requiringTitle: false
            )
        )
    }

    /// 预览只藏「你正看着的那一扇」，而且只在你正用的那个应用里藏 ——
    /// 别的应用的同号窗口不受影响。
    @Test func onlyTheWindowYouAreLookingAtIsHiddenAndOnlyInItsOwnApp() {
        let current = CurrentWindow(processIdentifier: 42, id: 7)
        #expect(current.hiddenWindow(inAppWith: 42) == 7)
        #expect(current.hiddenWindow(inAppWith: 99) == nil)
    }

    /// Fullscreen Chrome puts untitled normal-layer toolbar/container surfaces
    /// ahead of the titled page in the on-screen window list. The page ID is
    /// what ScreenCaptureKit previews and therefore the one Orbit must hide.
    @Test func currentWindowSkipsChromesUntitledFullscreenSurfaces() {
        let size = OrbitPreferences.minimumRealWindowSize
        func window(id: Int, title: String?) -> [String: Any] {
            var value: [String: Any] = [
                kCGWindowOwnerPID as String: 42,
                kCGWindowNumber as String: id,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: [
                    "X": 0,
                    "Y": 0,
                    "Width": size.width + 1,
                    "Height": size.height + 1
                ]
            ]
            if let title { value[kCGWindowName as String] = title }
            return value
        }

        let windows = [
            window(id: 804, title: nil),
            window(id: 735, title: "Current page")
        ]

        #expect(
            WindowServerInspector.frontWindow(
                in: windows,
                ownedBy: 42,
                requiringTitle: true
            ) == 735
        )
    }

    /// 没有屏幕录制权限时所有标题都读成 nil，此时还硬要一个标题，等于答不出
    /// 「你正看着哪一扇窗」——而那是「当前应用要不要给一张卡」的起点，整条
    /// 「切到同一应用的另一扇窗」会跟着一起消失。要求标题必须跟着权限走。
    @Test func theFrontWindowStaysResolvableWithoutScreenRecording() {
        let size = OrbitPreferences.minimumRealWindowSize
        func window(id: Int) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: 42,
                kCGWindowNumber as String: id,
                kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: [
                    "X": 0,
                    "Y": 0,
                    "Width": size.width + 1,
                    "Height": size.height + 1
                ]
            ]
        }

        // 权限不在时窗口表里一个标题都没有。
        let untitled = [window(id: 804), window(id: 735)]

        #expect(
            WindowServerInspector.frontWindow(
                in: untitled,
                ownedBy: 42,
                requiringTitle: false
            ) == 804
        )
        #expect(
            WindowServerInspector.frontWindow(
                in: untitled,
                ownedBy: 42,
                requiringTitle: true
            ) == nil
        )
    }

    /// 对一个应用首次发 Apple Event 会弹系统授权框，而脚本一直阻塞到那个框被
    /// 回答为止。等用户一分钟后才点「不允许」，他早就在做别的事了 —— 这时候再
    /// 兜底激活一个应用是打断，不是把这次切换做完。
    @Test func aLateAppleEventsAnswerNoLongerActivatesTheApp() {
        #expect(ScriptedWindowFocus.fallbackActivationIsStillRelevant(elapsed: 0))
        #expect(ScriptedWindowFocus.fallbackActivationIsStillRelevant(
            elapsed: OrbitPreferences.maximumSwitchFallbackDelay
        ))
        #expect(!ScriptedWindowFocus.fallbackActivationIsStillRelevant(
            elapsed: OrbitPreferences.maximumSwitchFallbackDelay + 0.01
        ))
        #expect(!ScriptedWindowFocus.fallbackActivationIsStillRelevant(elapsed: 60))
    }

    /// A Window-menu press already switches Spaces inside the current app.
    /// Reactivating that process afterwards can restore its old fullscreen
    /// window. Only a target app that was not frontmost needs activation.
    @Test func currentAppWindowMenuSwitchIsNotUndoneByReactivation() {
        #expect(!ScriptedWindowFocus.needsActivationAfterWindowMenu(
            targetProcess: 42,
            originatingFrontmostProcess: 42
        ))
        #expect(ScriptedWindowFocus.needsActivationAfterWindowMenu(
            targetProcess: 42,
            originatingFrontmostProcess: 99
        ))
        #expect(ScriptedWindowFocus.needsActivationAfterWindowMenu(
            targetProcess: 42,
            originatingFrontmostProcess: nil
        ))
    }

    /// `cannotComplete` means the target app did not answer before the AX
    /// timeout; Apple explicitly warns that the requested action may still
    /// have happened. Treating it as failure would run the fallback and undo
    /// a fullscreen Space switch that is already underway.
    @Test func anAXTimeoutDoesNotCancelAPossiblyAcceptedWindowMenuAction() {
        #expect(ScriptedWindowFocus.actionWasAccepted(.success))
        #expect(ScriptedWindowFocus.actionWasAccepted(.cannotComplete))
        #expect(!ScriptedWindowFocus.actionWasAccepted(.actionUnsupported))
        #expect(!ScriptedWindowFocus.actionWasAccepted(.invalidUIElement))
    }

    /// Chrome can expose an AX window and return success for `AXRaise` even
    /// though that fullscreen window remains on another Space. Same-process,
    /// off-screen targets must continue to the Window-menu fallback; ordinary
    /// same-Space raises and cross-application activation remain valid.
    @Test func aSuccessfulAXRaiseCannotFinishASameAppCrossSpaceSwitch() {
        #expect(!WindowPreviewService.directFocusCanCompleteSwitch(
            focusSucceeded: true,
            targetWasOnScreen: false,
            targetProcess: 42,
            originatingFrontmostProcess: 42
        ))
        #expect(WindowPreviewService.directFocusCanCompleteSwitch(
            focusSucceeded: true,
            targetWasOnScreen: true,
            targetProcess: 42,
            originatingFrontmostProcess: 42
        ))
        #expect(WindowPreviewService.directFocusCanCompleteSwitch(
            focusSucceeded: true,
            targetWasOnScreen: false,
            targetProcess: 42,
            originatingFrontmostProcess: 99
        ))
        #expect(!WindowPreviewService.directFocusCanCompleteSwitch(
            focusSucceeded: false,
            targetWasOnScreen: true,
            targetProcess: 42,
            originatingFrontmostProcess: 99
        ))
    }

    /// Window 菜单靠内容认，不靠菜单标题 —— 标题跟着应用自己的界面语言走。
    /// History/Bookmarks 可能回显*一个*窗口标题（当前页面），只有 Window 菜单
    /// 全都列；两个不同命中是判据。
    @Test func windowMenuIsRecognisedByItsContentsNotItsTitle() {
        let windows = ["Browser Organizer", "【百战程序员】Agent智能体开发"]
        // 真正的 Window 菜单：两个窗口标题都在（还有别的条目）
        #expect(ScriptedWindowFocus.isWindowMenu(
            itemTitles: ["Minimize", "Zoom", "", "Browser Organizer", "【百战程序员】Agent智能体开发"],
            windowTitles: windows
        ))
        // History 菜单：只回显了一个窗口标题
        #expect(!ScriptedWindowFocus.isWindowMenu(
            itemTitles: ["Home", "Browser Organizer", "Recently Closed"],
            windowTitles: windows
        ))
        // 单窗口时判据不可信，直接拒绝（调用方也不该走到这里）
        #expect(!ScriptedWindowFocus.isWindowMenu(
            itemTitles: ["Browser Organizer"],
            windowTitles: ["Browser Organizer"]
        ))
    }

    /// 生成的脚本必须把标题作为字面量嵌入，且带超时保护 ——
    /// Apple Events 默认超时两分钟，卡住的应用不能拖住 Orbit。
    @Test func appleScriptCarriesEscapedTitleAndTimeout() {
        let script = ScriptedWindowFocus.script(
            bundleIdentifier: "com.google.Chrome",
            title: #"A "B" C"#
        )
        #expect(script.contains(#"application id "com.google.Chrome""#))
        #expect(script.contains(#"A \"B\" C"#))
        #expect(script.contains("with timeout of"))
        // 空名字的窗口什么都不匹配；每个标题都以空串开头，不挡会误中无名窗口。
        #expect(script.contains(#"(n is not "")"#))
        // 脚本不自己激活应用：要不要激活由调用方在确认这次切换仍是当前这次后决定。
        #expect(!script.contains("activate"))
    }

}
