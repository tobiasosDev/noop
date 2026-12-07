#if os(iOS)
import SwiftUI
import StrandDesign

/// iOS navigation shell. macOS uses a `NavigationSplitView` sidebar (`RootView`); on iPhone the
/// natural analogue is a `TabView` with the most-used screens as tabs and everything else under a
/// "More" list. Every screen is the same `StrandDesign`-built view the macOS app uses.
struct RootTabView: View {
    /// #1841: shared with Android by NAME and meaning, not by storage — the two platforms keep their own
    /// stores, exactly as the Clock format setting does.
    ///
    /// Default FALSE here while Android defaults true, and the divergence is deliberate. Apple's forums
    /// report `.tabBarMinimizeBehavior(.onScrollDown)` failing to trigger in tabs built on
    /// `NavigationStack(path:)` — which is every primary tab in this file, bound deliberately so a tab
    /// root can pop and re-scroll. So this may well be inert on our structure, and defaulting ON would
    /// advertise a behaviour that never happens. Off until someone confirms it on an iOS 26 device.
    /// The Coach master switch, under the same `noop.` key Android writes. Default ON, so every install
    /// that shipped with the tab is unchanged.
    ///
    /// Not tab chrome: with this off the AI is off. The tab goes, the Today launcher card goes, and the
    /// daily brief is cancelled, because the brief calls a provider from the BACKGROUND with no UI
    /// attached and would otherwise keep posting AI notifications for a feature the wearer switched off.
    @AppStorage("noop.coachEnabled") private var coachEnabled = true
    @AppStorage("noop.bottomBarAutoHide") private var bottomBarAutoHide = false

    /// The live gym session, owned at the app root — see `LiftSessionController`.
    @EnvironmentObject private var liftSession: LiftSessionController
    /// External entry points must wait until the mandatory first-run gates have completed. The root owns
    /// that state; keeping it explicit here prevents this shell's window-level sheet from covering a gate.
    let homeScreenQuickActionsEnabled: Bool

    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var repo: Repository
    /// Cross-screen navigation requests (e.g. Live → "Manage devices"). Devices isn't a tab — it lives
    /// behind the More list — so a request presents it as a sheet, matching the quick-action screens.
    @EnvironmentObject private var router: NavRouter
    /// The scene-local receiver for actions chosen from NOOP's Home Screen icon menu.
    @EnvironmentObject private var homeScreenQuickActions: HomeScreenQuickActionSceneDelegate

    /// Which quick-action screen the centre FAB is presenting (nil = sheet closed).
    @State private var quickAction: QuickAction?
    /// Set while the morning-journal read is in flight, so a second activation cannot present twice.
    @State private var morningJournalCheckInFlight = false
    /// Presents the Devices manager (pair / switch bands) when a screen asks the shell to open it.
    @State private var showDevices = false
    /// Presents the Updates inbox from the quick-action sheet's Updates row.
    @State private var showUpdatesInbox = false
    /// A routed v5 pillar screen (Insights hub / Lab Book / fused record / Rhythm) presented as a sheet
    /// when a hub row deep-links to it via NavRouter. nil = closed.
    @State private var routedPillar: NavRouter.Destination?
    /// Selected tab — bound so tab switches can crossfade (README §Motion: ~240ms opacity swap
    /// between tab roots, calm easing). Defaults to Today.
    @State private var selectedTab: Int = 0
    /// One `NavigationPath` per tab, indexed by tab tag. Re-tapping the already-active tab pops
    /// that tab's stack to its root (#135) by clearing its path — an animated pop that leaves the
    /// root view alive, so an at-root re-tap keeps scroll position and never re-runs `.task`
    /// (#198; the #197 resetID/`.id()` rebuild reset both). Requires the tab roots' first-hop
    /// links to push `TabRoute`/`MoreDestination` VALUES — closure-destination links bypass the path.
    @State private var tabPaths: [NavigationPath] = Array(repeating: NavigationPath(), count: 5)
    /// One scroll-to-top token per tab. Bumped when the user re-taps the active tab while it's ALREADY
    /// at its root — the other half of the iOS convention #197/#198 left unserved (an at-root re-tap was
    /// a no-op). Threaded into each tab's root via `\.scrollToTopSignal`; ScreenScaffold / LiquidTodayView
    /// scroll to their top anchor when their tab's token changes.
    @State private var scrollTop: [Int] = Array(repeating: 0, count: 5)
    /// V8 liquid redesign is the default Today; the Settings toggle lets a user fall back to the classic
    /// Today if they prefer it (keyed identically to the SettingsView toggle). Default ON.
    @AppStorage("noop.liquidTodayEnabled") private var liquidTodayEnabled = true

    /// The Today tab root, honouring the liquid/classic preference.
    @ViewBuilder private var todayTabRoot: some View {
        if liquidTodayEnabled { LiquidTodayView() } else { TodayView() }
    }

    /// Native tab selection binding. SwiftUI sends taps on the already-selected item through the
    /// setter, which lets the system tab bar retain the app's refresh / pop-to-root / scroll-to-top
    /// convention without placing a custom hit-testing layer over the platform bar.
    private var nativeTabSelection: Binding<Int> {
        Binding(
            get: { selectedTab },
            set: { tag in
                if tag == selectedTab {
                    reselectTab(tag)
                } else {
                    selectedTab = tag
                }
            }
        )
    }

    private func reselectTab(_ tag: Int) {
        Task { await repo.refresh() }
        if !tabPaths[tag].isEmpty {
            tabPaths[tag] = NavigationPath()
        } else {
            scrollTop[tag] += 1
        }
    }

    /// The anywhere-swipe tab-switch drag (2026-07-02). Held as a property so the attachment site can
    /// enable or disable it through a `GestureMask` instead of attaching it conditionally: a conditional
    /// attachment changes view identity, and this condition toggles on every push and pop, which would
    /// rebuild the tab roots underneath it. The same class of rebuild is what #197 caused with an
    /// `.id()` reset and #198 had to undo — it lost scroll position and re-ran `.task`.
    ///
    /// Only a decisive horizontal flick switches tabs, and Today is carved out because it uses
    /// horizontal swipe to change DAYS. Both thresholds are unchanged from the original gesture.
    private var tabSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { v in
                // Today (tab 0) uses horizontal swipe to change DAYS, so tab-swipe is off there.
                guard selectedTab != 0 else { return }
                let dx = v.translation.width, dy = v.translation.height
                guard abs(dx) > 60, abs(dx) > abs(dy) * 1.6 else { return }
                let next = min(4, max(0, selectedTab + (dx < 0 ? 1 : -1)))
                if next != selectedTab {
                    withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)) { selectedTab = next }
                }
            }
    }

    /// The v2 floating tab bar's items, in tab-tag order. Coach drops out with the master switch; the
    /// tags stay literal (see the TabView below) so More remains tag 4 in both shapes.
    private var tabBarItems: [NoopTabItem] {
        var items: [NoopTabItem] = [
            NoopTabItem(id: 0, title: "Today", icon: "squares-four"),
            NoopTabItem(id: 1, title: "Trends", icon: "chart-line-up"),
            NoopTabItem(id: 2, title: "Sleep", icon: "bed"),
        ]
        if coachEnabled { items.append(NoopTabItem(id: 3, title: "Coach", icon: "sparkle")) }
        items.append(NoopTabItem(id: 4, title: "More", icon: "dots-three"))
        return items
    }

    /// A pushed screen that needs the whole height (a running workout, a full-screen chart) hides the
    /// floating bar through `noopHidesTabBar()`; the preference is collected here.
    @State private var tabBarHiddenByScreen = false

    /// The unfolded iPhone Duo's book layout (`DuoSpread`), resolved from the window the shell is in.
    /// Inactive on every other device and pose, which keeps the phone layout exactly as it was.
    @State private var duo = DuoSpread.inactive
    /// The side column's avatar opens Settings, as the Today header's does on the phone layout.
    @State private var showSideSettings = false
    @State private var unfoldCarry: UnfoldCarry?
    @EnvironmentObject private var profile: ProfileStore

    var body: some View {
        // v2: the system tab bar is hidden on every tab (`tab(…)` below) and replaced by the floating
        // black-glass capsule of the v2 kit, drawn over the content with a fade beneath it. Selection
        // still runs through the native TabView, so tab identity, paths and scroll state are unchanged;
        // a tap on the active item goes through the same reselect path as before.
        TabView(selection: nativeTabSelection) {
            tab(todayTabRoot, "Today", "square.grid.2x2", path: $tabPaths[0], scrollSignal: scrollTop[0]).tag(0)
            tab(TrendsView(), "Trends", "chart.line.uptrend.xyaxis", path: $tabPaths[1], scrollSignal: scrollTop[1]).tag(1)
            tab(SleepView(), "Sleep", "bed.double", path: $tabPaths[2], scrollSignal: scrollTop[2]).tag(2)
            // K3: Coach promoted to a top-level tab (was behind the More list). The sparkles icon
            // matches the More-tab row and the macOS sidebar entry.
            // Conditional on the master switch. The tags stay LITERAL rather than being renumbered when
            // Coach is absent: `tabPaths` and `scrollTop` are indexed by tag, and More stays tag 4 in both
            // shapes, so a wearer's More tab keeps its identity, its navigation path and its scroll
            // position across a flip instead of inheriting Coach's.
            if coachEnabled {
                tab(CoachView(), "Coach", "sparkles", path: $tabPaths[3], scrollSignal: scrollTop[3]).tag(3)
            }
            moreTab(path: $tabPaths[4], scrollSignal: scrollTop[4]).tag(4)
        }
        .background(NoopVisualStyle.canvas.ignoresSafeArea())
        .tint(StrandPalette.textPrimary)
        .onPreferenceChange(NoopTabBarHiddenKey.self) { tabBarHiddenByScreen = $0 }
        // Unfolded Duo: the avatar, the strap and quick actions stand in the system's trailing column,
        // above the system tab bar that Apple's own apps show there (see `tab(…)`).
        .overlay {
            if duo.isActive {
                DuoSideControls(duo: duo,
                                avatarData: profile.avatarImageData,
                                quickActionsShown: duoQuickActionsShown,
                                onAvatar: { withAnimation(Self.sheetEase) { showSideSettings = true } },
                                onQuickActions: { router.requestQuickActions() },
                                quickActions: { quickActionMenu(showsGrabber: false) })
                    .transition(.opacity)
            }
        }
        // Unfolded Duo: what the phone presents as a sheet opens on the trailing page, so nothing sits
        // across the hinge. Above every tab, so it covers whatever that tab had open there.
        .overlay(alignment: .topTrailing) {
            if duo.isActive, let page = duoShellPage {
                DuoShellPage(duo: duo, onClose: closeDuoShellPage) { page }
            }
        }
        .overlay(alignment: .bottom) {
            if !tabBarHiddenByScreen && !duo.isActive {
                ZStack(alignment: .bottom) {
                    NoopTabBarFade()
                    NoopFloatingTabBar(items: tabBarItems, selection: selectedTab) { tag in
                        nativeTabSelection.wrappedValue = tag
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 22)
                }
                .ignoresSafeArea(edges: .bottom)
                .ignoresSafeArea(.keyboard)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: tabBarHiddenByScreen)
        // Reads the window the shell lives in. The Duo's pose changes the window, never this view's
        // identity, so a fold or unfold only re-lays the same tabs out.
        .background {
            DuoWindowProbe { size, insets in
                let resolved = DuoSpread.resolve(
                    windowWidth: size.width, windowHeight: size.height,
                    leadingInset: insets.left, trailingInset: insets.right,
                    isPhone: UIDevice.current.userInterfaceIdiom == .phone)
                guard resolved != duo else { return }
                if resolved.isActive && !duo.isActive { carryShellScreenAcrossUnfold() }
                duo = resolved
            }
            .allowsHitTesting(false)
        }
        // Settings opened from the side column stays open as a sheet when the Duo is folded.
        .sheet(isPresented: phoneOnly($showSideSettings), onDismiss: restoreUnfoldCarry) {
            sideSettingsScreen
        }
        // Switching Coach off while STANDING on it leaves `selectedTab` pointing at a tag no tab claims
        // any more, which renders as an empty tab rather than as an error. Send that wearer to Today, and
        // only in that case, so a flip made from anywhere else does not move them.
        .onChangeCompat(of: coachEnabled) { enabled in
            if !enabled && selectedTab == 3 { selectedTab = 0 }
        }
        // #1841: the same "Hide bar when scrolling" preference Android drives its own bar with. Here the
        // system owns the behaviour — iOS 26's tab bar MINIMISES to a pill on scroll down rather than
        // sliding away entirely, so this is the platform's read of the same intent, not a copy of ours.
        .noopTabBarAutoHide(bottomBarAutoHide)
            // Tab crossfade — README §Motion: ~240ms opacity swap between tab roots, global calm
            // easing cubic-bezier(0.22,1,0.36,1).
            .animation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24), value: selectedTab)
            // Swipe left/right anywhere to move between tabs (2026-07-02), but ONLY while the current
            // tab is at its root. Attaching this ancestor drag gesture unconditionally defeated the
            // edge-restriction of a pushed NavigationStack screen's native interactive-pop gesture —
            // any More-tab subscreen (Settings, Devices, …) became draggable/rubber-banding from
            // anywhere, not just the left edge (#519). Disabling the recognizer once a push is active,
            // rather than just gating the onEnded action, is what stops the interference: the action
            // never runs early enough, because the recognizer competes during recognition.
            //
            // The mask does that WITHOUT changing view identity. #519 attached the gesture through a
            // conditional ViewModifier, which put the two states in separate _ConditionalContent
            // branches — and since this condition toggles on every push and pop, each navigation
            // rebuilt the whole TabView subtree and could reset @State inside the tab roots (scroll
            // offsets, chart ranges, expanded sections). `including:` keeps one view type in both
            // states, so nothing is torn down.
            //
            // The mask MUST be `.subviews`, not `.none`. `.subviews` means "enable the subview
            // hierarchy's gestures, disable the added one" — exactly this requirement. `.none` disables
            // the subview hierarchy TOO, which on a pushed screen would take out scrolling, taps and the
            // interactive-pop itself: far worse than the bug being fixed.
            //
            // Off on an unfolded Duo: the system tab bar switches tabs there, and a flick on a page is a flick on
            // that page.
            .simultaneousGesture(tabSwipeGesture,
                                 including: tabPaths[selectedTab].isEmpty && !duo.isActive ? .all : .subviews)
        .task {
            await repo.refresh()
            // Backup & Sync: on-launch catch-up (see RootView). Detached + utility priority so a
            // 100MB+ whole-DB ZIP never blocks startup; gated on the auto toggle (default OFF). (Must-fix #4.)
            let backupRepo = repo
            Task.detached(priority: .utility) {
                await FolderBackup.catchUpIfDue(checkpoint: { await backupRepo.checkpointForBackup() })
            }
        }
        // Quick-action sheet presents with the calm easing (~0.42s) per the README sheet spec —
        // the easing is applied where `quickAction` is set (see `presentQuickAction`), keeping the
        // animation scoped to the sheet rather than the whole shell.
        .sheet(item: phoneOnly($quickAction), onDismiss: restoreUnfoldCarry) { action in
            quickActionDestination(action)
        }
        // Live's "Manage devices" affordance (and any future cross-screen link to Devices) routes here:
        // present the Devices manager in its own nav stack, the same way the quick-action screens do.
        .sheet(isPresented: phoneOnly($showDevices), onDismiss: restoreUnfoldCarry) {
            devicesScreen
        }
        .sheet(isPresented: phoneOnly($showUpdatesInbox), onDismiss: restoreUnfoldCarry) {
            UpdatesInboxView(onClose: { showUpdatesInbox = false })
        }
        // v5 pillar deep-links (Insights hub / Lab Book / fused record / Rhythm) present as a sheet in
        // their own nav stack — the same idiom the quick-action + Devices screens use on iPhone.
        .sheet(item: phoneOnly($routedPillar), onDismiss: restoreUnfoldCarry) { dest in
            pillarScreen(dest)
        }
        // Honour a router request: Devices keeps its dedicated sheet; the v5 pillars route through the
        // shared pillar sheet. Cleared so the same tap can fire again later.
        .onChange(of: router.requestedDestination) { _, dest in
            switch dest {
            case .devices:
                showDevices = true
                router.requestedDestination = nil
            case .insightsHub, .labBook, .fusedRecord, .rhythm, .alarms:
                routedPillar = dest
                router.requestedDestination = nil
            case .coach:
                // K3: Coach is now a top-level tab (tag 3) — switch to it directly instead of
                // presenting it as a pillar sheet.
                //
                // Guarded on the master switch, because this route is reachable with Coach OFF. A brief
                // notification already sitting in Notification Centre still calls `openCoach()` when it is
                // tapped (StrandApp wires `onCoachBriefTapped` to it), and with no tab claiming tag 3 the
                // wearer would land on a BLANK tab. Dropping the request leaves them where they were, which
                // is the honest answer for a feature that is switched off.
                guard coachEnabled else {
                    router.requestedDestination = nil
                    break
                }
                withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)) { selectedTab = 3 }
                router.requestedDestination = nil
            case .trends:
                // Trends is a primary tab on iPhone (not a pillar sheet) — switch to it.
                withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)) { selectedTab = 1 }
                router.requestedDestination = nil
            case .activeWorkout:
                // The Today active-workout indicator opens Live through the quick-action Live sheet; once
                // it's up, LiveView consumes the one-shot `presentActiveWorkout` flag and presents the
                // in-exercise screen. Calm sheet easing, matching the other quick-action presents.
                withAnimation(Self.sheetEase) { quickAction = .live }
                router.requestedDestination = nil
            case .liveSession:
                // Live Sessions is presented from Today's own Start entry (a cover, not a routed sheet),
                // so a deep-link lands on the Today tab where that entry lives.
                withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)) { selectedTab = 0 }
                router.requestedDestination = nil
            case .journal:
                // The #627 Today journal widget opens the journal through the quick-action Journal sheet
                // (InsightsView), matching the FAB's "Log journal" action. Calm sheet easing.
                withAnimation(Self.sheetEase) { quickAction = .journal }
                router.requestedDestination = nil
            case nil:
                break
            }
        }
        // A screen's top-bar "+" routes here: open the quick-action sheet, then clear the flag.
        .onChange(of: router.quickActionsRequested) { _, req in
            if req {
                withAnimation(Self.sheetEase) { quickAction = .menu }
                router.quickActionsRequested = false
            }
        }
        // A cold-launch selection is already pending when this shell appears; a warm selection arrives
        // through the change callback. Both route through the same screens as the centre FAB.
        .onAppear {
            presentPendingHomeScreenQuickActionIfPossible()
            presentMorningJournalIfNeeded()
        }
        .onChange(of: homeScreenQuickActions.pendingAction) { _, _ in
            presentPendingHomeScreenQuickActionIfPossible()
        }
        .onChange(of: homeScreenQuickActionsEnabled) { _, _ in
            presentPendingHomeScreenQuickActionIfPossible()
            presentMorningJournalIfNeeded()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { presentMorningJournalIfNeeded() }
        }
        // The running gym session, reachable from ANY tab. It sits above the tab bar rather than
        // inside the Lift Log screen, because a workout outlives whichever screen you wandered to —
        // and because swiping the sheet away must minimise the session, not end it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if liftSession.isActive {
                LiftSessionBar()
                    .padding(.horizontal, 14)
                    // Clear the floating tab bar with the same constant every screen uses, or the
                    // session bar sits on top of the tab labels.
                    .padding(.bottom, duo.isActive ? 12 : NoopMetrics.tabBarClearance)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: liftSession.isActive)
        // A session left running by a previous launch is back before this view exists
        // (`LiftSessionController.resumeSaved`, from `StrandiOSApp.init`), as the BAR — not as a sheet
        // thrown in the user's face; they open it when they want it.
        .sheet(isPresented: $liftSession.isPresented) {
            LiftSessionView { }
        }
    }

    /// Mandatory launch gates defer an external action. Once the shell is available, an explicit Home
    /// Screen choice supersedes any ordinary shell sheet; choosing the already-open destination simply
    /// consumes the request and leaves that screen in place.
    private func presentPendingHomeScreenQuickActionIfPossible() {
        guard homeScreenQuickActionsEnabled,
              let action = homeScreenQuickActions.pendingAction else { return }

        let destination: QuickAction = switch action {
        case .liveHeartRate: .live
        case .startWorkout: .workout
        case .logJournal: .journal
        case .breathe: .breathe
        }
        homeScreenQuickActions.consume(action)
        withAnimation(Self.sheetEase) {
            showDevices = false
            routedPillar = nil
            quickAction = destination
        }
    }

    /// Opens yesterday's journal when the app becomes active in the morning.
    ///
    /// All of these have to hold: the journal reminder is on, local time is 04:00 inclusive through
    /// 12:00 exclusive, this calendar day has not already auto-presented (`JournalMorningPrompt.shownDayKey`),
    /// yesterday has no native journal answers, first-run gates are done, and no other sheet is up.
    /// The day key is written when the sheet is presented, so dismissing it does not open it again.
    private func presentMorningJournalIfNeeded() {
        guard scenePhase == .active else { return }
        guard homeScreenQuickActionsEnabled else { return }
        guard PuffinExperiment.journalReminderEnabled else { return }
        guard !morningJournalCheckInFlight else { return }
        guard quickAction == nil, routedPillar == nil, !showDevices, !showUpdatesInbox else { return }
        guard homeScreenQuickActions.pendingAction == nil else { return }
        guard !liftSession.isPresented else { return }

        let now = Date()
        let calendar = Calendar.current
        let todayKey = Repository.localDayKey(now)
        let shown = UserDefaults.standard.string(forKey: JournalMorningPrompt.shownDayKey)
        guard JournalMorningPrompt.shouldPresent(
            now: now, calendar: calendar, shownDay: shown, todayKey: todayKey, yesterdayAnswered: false
        ) else { return }

        morningJournalCheckInFlight = true
        Task {
            let yesterday = calendar.date(byAdding: .day, value: -1, to: now) ?? now
            let yesterdayKey = Repository.localDayKey(yesterday)
            let logged = await repo.nativeJournalDays(from: yesterdayKey, to: yesterdayKey)
            let answered = logged.contains(yesterdayKey)
            let stillNow = Date()
            let stillToday = Repository.localDayKey(stillNow)
            let stillShown = UserDefaults.standard.string(forKey: JournalMorningPrompt.shownDayKey)
            let stillClear = quickAction == nil && routedPillar == nil && !showDevices && !showUpdatesInbox
                && homeScreenQuickActions.pendingAction == nil && !liftSession.isPresented
                && homeScreenQuickActionsEnabled && PuffinExperiment.journalReminderEnabled
                && scenePhase == .active
            let stillDue = JournalMorningPrompt.shouldPresent(
                now: stillNow, calendar: Calendar.current, shownDay: stillShown,
                todayKey: stillToday, yesterdayAnswered: answered)
            morningJournalCheckInFlight = false
            guard stillClear, stillDue else { return }
            UserDefaults.standard.set(stillToday, forKey: JournalMorningPrompt.shownDayKey)
            router.openJournal(day: 1)
        }
    }

    /// A routed v5 pillar screen wrapped in its own nav stack + Done button (mirrors `quickScreen`).
    @ViewBuilder
    private func pillarScreen(_ dest: NavRouter.Destination) -> some View {
        NavigationStack {
            Group {
                switch dest {
                case .insightsHub: InsightsHubView()
                case .labBook: LabBookView()
                case .fusedRecord: FusedRecordHost()
                case .rhythm: RhythmHost(onClose: { routedPillar = nil })
                case .devices: DevicesView()
                // .trends is never presented as a pillar sheet on iPhone (it's a primary tab — the
                // requestedDestination handler switches `selectedTab` instead), but the switch must stay
                // exhaustive. Fall back to Trends inside the sheet host if it ever arrives here.
                case .trends: TrendsView()
                // .activeWorkout routes through the quick-action Live sheet (handled above); this keeps the
                // switch exhaustive and falls back to Live if it ever reaches the pillar host.
                case .activeWorkout: LiveView()
                // .liveSession routes to the Today tab (handled above — its Start entry owns the cover);
                // this keeps the switch exhaustive and falls back to Today if it ever reaches the host.
                case .liveSession: LiquidTodayView()
                // .journal opens through the quick-action Journal sheet (handled above); this keeps the
                // switch exhaustive and falls back to the journal's Insights host if it ever reaches here.
                case .journal: InsightsView()
                // .coach switches to the Coach tab (handled above — the morning-brief tap-through and the
                // #1862 launcher both arrive that way, the launcher's question riding on
                // `AICoachEngine.pendingPrompt`); this keeps the switch exhaustive and falls back to Coach if
                // it ever reaches the host.
                case .coach: CoachView()
                case .alarms: SmartAlarmView()
                }
            }
            // The Trends/Today fallbacks above emit TabRoute value pushes (#198), which need a
            // destination registered in THIS sheet's stack to resolve.
            .tabRouteDestinations()
            .modifier(SheetScreenChrome { routedPillar = nil })
        }
        .noopSheetPresentation(largeFirst: true)
    }

    /// Calm-easing curve (cubic-bezier(0.22,1,0.36,1)) at the README sheet-present duration.
    private static let sheetEase = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.42)

    // MARK: - Quick-action sheet

    /// Routes a chosen quick action to the existing screen, or shows the action menu itself.
    @ViewBuilder
    private func quickActionDestination(_ action: QuickAction) -> some View {
        switch action {
        case .menu:
            quickActionMenu(showsGrabber: true)
            .presentationDetents([.height(476)])
            .presentationDragIndicator(.hidden)
            // v2 sheet surface; the sheet draws its own grab handle and close circle.
            .presentationBackground { NoopSheetBackground() }
            .presentationCornerRadius(NoopVisualStyle.heroRadius)
        case .live:
            quickScreen(LiveView())
        case .workout:
            quickScreen(WorkoutsView())
        case .journal:
            quickScreen(InsightsView())
        case .breathe:
            quickScreen(BreathingView())
        }
    }

    /// The quick-action menu: a sheet on the phone, a popover from the side column on an unfolded Duo.
    private func quickActionMenu(showsGrabber: Bool) -> some View {
        QuickActionSheet(onPick: { picked in
            // Swap the menu for the chosen destination on the next runloop so the sheet
            // re-presents cleanly (avoids dismiss/re-present races). Calm easing on re-present.
            quickAction = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation(Self.sheetEase) { quickAction = picked }
            }
        }, onUpdates: {
            // The Updates inbox is its own sheet (the same one Today's header bell opens), so the menu
            // closes first and the inbox presents on the next runloop, like a picked destination.
            quickAction = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation(Self.sheetEase) { showUpdatesInbox = true }
            }
        }, showsGrabber: showsGrabber)
    }

    // MARK: - Unfolded Duo presentations

    /// A sheet binding that presents only on the phone layout. On an unfolded Duo the same state opens
    /// on the trailing page (`duoShellPage`) instead, so folding or unfolding moves an open screen between
    /// the two forms rather than closing it.
    private func phoneOnly(_ binding: Binding<Bool>) -> Binding<Bool> {
        duo.isActive ? .constant(false) : binding
    }

    private func phoneOnly<Item>(_ binding: Binding<Item?>) -> Binding<Item?> {
        duo.isActive ? .constant(nil) : binding
    }

    /// The quick-action menu's popover in the side column. It reads the same state the phone's sheet does.
    private var duoQuickActionsShown: Binding<Bool> {
        Binding(
            get: { quickAction == .menu },
            set: { shown in if !shown && quickAction == .menu { quickAction = nil } }
        )
    }

    /// What an unfolded Duo shows on its trailing page in place of a sheet, newest request first.
    private var duoShellPage: AnyView? {
        if let action = quickAction, action != .menu { return AnyView(quickActionDestination(action)) }
        if let dest = routedPillar { return AnyView(pillarScreen(dest)) }
        if showDevices { return AnyView(devicesScreen) }
        if showUpdatesInbox { return AnyView(UpdatesInboxView(onClose: { showUpdatesInbox = false })) }
        if showSideSettings { return AnyView(sideSettingsScreen) }
        return nil
    }

    /// The screen a sheet held when the Duo was unfolded under it (see `carryShellScreenAcrossUnfold`).
    struct UnfoldCarry {
        var quickAction: QuickAction?
        var routedPillar: NavRouter.Destination?
        var devices = false
        var updates = false
        var settings = false
    }

    /// Unfolding with a sheet up swaps that sheet for the trailing page. Taking the sheet down writes a nil
    /// into its binding on the way out, which would close the very screen the page is about to show, so
    /// the open screen is noted here and put back once the sheet reports it has gone (`restoreUnfoldCarry`).
    private func carryShellScreenAcrossUnfold() {
        let carry = UnfoldCarry(quickAction: quickAction == .menu ? nil : quickAction,
                                routedPillar: routedPillar, devices: showDevices,
                                updates: showUpdatesInbox, settings: showSideSettings)
        guard carry.quickAction != nil || carry.routedPillar != nil || carry.devices || carry.updates
                || carry.settings else { return }
        unfoldCarry = carry
    }

    /// Every shell sheet's `onDismiss`: on an unfolded Duo, reopen the carried screen on the trailing page.
    private func restoreUnfoldCarry() {
        guard duo.isActive, let carry = unfoldCarry else { return }
        unfoldCarry = nil
        if let action = carry.quickAction { quickAction = action }
        if let pillar = carry.routedPillar { routedPillar = pillar }
        if carry.devices { showDevices = true }
        if carry.updates { showUpdatesInbox = true }
        if carry.settings { showSideSettings = true }
    }

    /// Closes whatever `duoShellPage` shows, in the same order it picks.
    private func closeDuoShellPage() {
        withAnimation(Self.sheetEase) {
            if let action = quickAction, action != .menu { quickAction = nil }
            else if routedPillar != nil { routedPillar = nil }
            else if showDevices { showDevices = false }
            else if showUpdatesInbox { showUpdatesInbox = false }
            else if showSideSettings { showSideSettings = false }
        }
    }

    /// Settings opened from the side column's avatar, in the shared sheet chrome.
    private var sideSettingsScreen: some View {
        NavigationStack {
            SettingsView()
                .modifier(SheetScreenChrome { showSideSettings = false })
        }
        .noopSheetPresentation(largeFirst: true)
    }

    /// Wraps a routed quick-action screen in its own nav stack with the shared sheet chrome
    /// (`SheetScreenChrome`), on the v2 sheet surface.
    private func quickScreen<V: View>(_ view: V) -> some View {
        NavigationStack {
            view
                .modifier(SheetScreenChrome { quickAction = nil })
        }
        .noopSheetPresentation(largeFirst: true)
    }

    /// The Devices manager wrapped in its own nav stack + Done button (mirrors `quickScreen`, but
    /// dismisses the dedicated `showDevices` sheet rather than the quick-action item).
    private var devicesScreen: some View {
        NavigationStack {
            DevicesView()
                .modifier(SheetScreenChrome { showDevices = false })
        }
        .noopSheetPresentation(largeFirst: true)
    }

    private func tab<V: View>(_ view: V, _ title: LocalizedStringKey, _ icon: String,
                              path: Binding<NavigationPath>, scrollSignal: Int) -> some View {
        // Each primary tab gets its OWN NavigationStack so the in-content NavigationLinks (e.g. the Today
        // dashboard card rows) both navigate AND render opaque. An ORPHANED NavigationLink (no
        // NavigationStack ancestor) renders its whole label in a disabled/translucent state — that was
        // washing the Today cards over the hero scene and dimming their text to grey (2026-06-23).
        // The root view hides the system nav bar (each screen draws its own in-content header); pushed
        // detail screens get their own nav bar + back button. The stack is bound to the tab's path so a
        // re-tap of the active tab can pop it to the root (#135/#198); the roots' first-hop links push
        // TabRoute values, registered here ONCE per stack (a double registration double-pushes, #38).
        NavigationStack(path: duo.isActive ? Self.duoLeadingPath(path) : path) {
            view
                .background(StrandPalette.surfaceBase.ignoresSafeArea())
                .toolbar(.hidden, for: .navigationBar)
                .tabRouteDestinations()
        }
        .environment(\.duoSpread, duo)
        // Unfolded Duo: what the tab root opens appears on the trailing page instead of covering the root.
        .overlay(alignment: .topTrailing) {
            if duo.isActive && !path.wrappedValue.isEmpty {
                DuoDetailPage(duo: duo, path: path) { $0.tabRouteDestinations() }
            }
        }
        // Drive this tab's root scroll-to-top on an at-root re-tap (#198 follow-up); read by ScreenScaffold
        // / LiquidTodayView inside. Only THIS tab's token changes on its reselect, so the others don't scroll.
        .environment(\.scrollToTopSignal, scrollSignal)
        .tabItem { Label(title, systemImage: icon) }
        // v2: the floating bar replaces the system one. An unfolded Duo shows the system bar instead,
        // which stands upright in the trailing status column there, the way Apple's own apps place it.
        .toolbar(duo.isActive ? .visible : .hidden, for: .tabBar)
    }

    // The "More" tab is the app's catch-all index (`MoreIndexView`): a strap summary hero and the
    // collapsible Insights / Body / Data / App groups, on the shared v2 page chrome.
    private func moreTab(path: Binding<NavigationPath>, scrollSignal: Int) -> some View {
        NavigationStack(path: duo.isActive ? Self.duoLeadingPath(path) : path) {
            MoreIndexView()
                .background(StrandPalette.surfaceBase.ignoresSafeArea())
                // The index draws its own large title, like the other tab roots.
                .toolbar(.hidden, for: .navigationBar)
                // The rows push MoreDestination VALUES so a re-tap of the More tab can pop them off the
                // bound path (#135/#198). Each destination keeps the per-screen wrapper the rows used to
                // apply inline (surfaceBase background, inline title bar, hidden bar background):
                // #1027 — a pushed sky-scaffold screen (Live, Workouts, Health, …) draws a full-bleed
                // backdrop; an opaque surfaceBase nav-bar band sat over it and clipped the top on scroll.
                // A hidden bar background keeps it edge-to-edge. On the flat screens this is visually
                // identical at rest — the destination's own surfaceBase background shows through the bar.
                .modifier(MoreDestinations())
        }
        .environment(\.duoSpread, duo)
        // Unfolded Duo: a More row opens on the trailing page, the index stays where it is.
        .overlay(alignment: .topTrailing) {
            if duo.isActive && !path.wrappedValue.isEmpty {
                DuoDetailPage(duo: duo, path: path) { $0.modifier(MoreDestinations()) }
            }
        }
        // Scroll the More index to the top on an at-root re-tap (#198 follow-up); read by its ScreenScaffold.
        .environment(\.scrollToTopSignal, scrollSignal)
        .tabItem { Label("More", systemImage: "ellipsis") }
        // v2: the floating bar replaces the system one; an unfolded Duo shows the system bar (see `tab`).
        .toolbar(duo.isActive ? .visible : .hidden, for: .tabBar)
    }
}

extension RootTabView {
    /// The leading page's stack on an unfolded Duo never pushes. A link on the tab root still appends its
    /// value, and this hands the result to the tab's real path, which drives the trailing page
    /// (`DuoDetailPage`). Folding swaps the real path back in, so whatever was open on the trailing page is
    /// then pushed over the root, exactly where the phone layout would have it.
    static func duoLeadingPath(_ path: Binding<NavigationPath>) -> Binding<NavigationPath> {
        Binding(
            get: { NavigationPath() },
            set: { opened in
                if !opened.isEmpty { path.wrappedValue = opened }
            }
        )
    }
}

/// The More index's `MoreDestination` routes with their per-screen wrapper, registered once per stack.
///
/// #1027 — a pushed sky-scaffold screen (Live, Workouts, Health, …) draws a full-bleed backdrop; an opaque
/// surfaceBase nav-bar band sat over it and clipped the top on scroll. A hidden bar background keeps it
/// edge-to-edge. On the flat screens this is visually identical at rest — the destination's own surfaceBase
/// background shows through the bar.
private struct MoreDestinations: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationDestination(for: MoreDestination.self) { route in
            route.destination
                .background(StrandPalette.surfaceBase.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
        }
    }
}

/// The trailing page of an unfolded Duo while something is open on it: its own navigation stack, bound
/// to the tab's path, laid over the root's trailing page. Popping the last screen closes it, which shows the
/// root's own trailing page again. Screens in it are laid out as on a phone: they get no spread of their own.
private struct DuoDetailPage<Routes: View>: View {
    let duo: DuoSpread
    @Binding var path: NavigationPath
    let routes: (AnyView) -> Routes

    var body: some View {
        NavigationStack(path: $path) {
            routes(AnyView(Color.clear.toolbar(.hidden, for: .navigationBar)))
        }
        .frame(width: duo.trailingPageWidth)
        .background(NoopVisualStyle.canvas.ignoresSafeArea(edges: .vertical))
        // As in `DuoShellPage`: keep the stack's ground out of the status column.
        .mask { Rectangle().padding(.vertical, -120) }
        .environment(\.duoSpread, .inactive)
        .environment(\.horizontalSizeClass, .compact)
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}

/// A screen the shell would present as a sheet on the phone, laid over an unfolded Duo's trailing page.
///
/// The page brings its own close circle. Inside a sheet the redesigned screens draw a back circle that
/// dismisses it, but that circle only appears when the screen is presented, and here it is not, so without
/// this row the page would have no way out.
private struct DuoShellPage<Content: View>: View {
    let duo: DuoSpread
    let onClose: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                NoopCircleButton("x", size: 34, accessibilityLabel: "Close", action: onClose)
            }
            .padding(.horizontal, NoopMetrics.screenHPadding)
            .padding(.top, 8)
            content()
        }
            .frame(width: duo.trailingPageWidth)
            .frame(maxHeight: .infinity)
            // Vertical only: the status column beside the page keeps showing the controls and tab bar.
            .background(NoopVisualStyle.canvas.ignoresSafeArea(edges: .vertical))
            // A navigation stack runs on under the horizontal safe area, and its opaque ground covered the
            // controls and the tab bar in the status column. End the page at its own trailing edge.
            .mask { Rectangle().padding(.vertical, -120) }
            .environment(\.duoSpread, .inactive)
            .environment(\.horizontalSizeClass, .compact)
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}

/// The unfolded Duo's controls in the system's trailing column, under the clock: the avatar, the strap
/// and quick actions. The system tab bar stands in the same column below them, so every control of the
/// open book sits on one edge and the two pages carry content only.
///
/// The column lies outside the safe area, so this view spans the whole window and places itself there.
private enum DuoSideColumn {
    /// The upright system tab bar's centre line, measured from the window's trailing edge (iOS 27.3).
    static let tabBarAxisFromEdge: CGFloat = 48
}

private struct DuoSideControls<QuickActionsMenu: View>: View {
    let duo: DuoSpread
    let avatarData: Data?
    @Binding var quickActionsShown: Bool
    let onAvatar: () -> Void
    let onQuickActions: () -> Void
    let quickActions: () -> QuickActionsMenu

    /// Clears the system clock and Wi-Fi glyph at the top of the column.
    private var topClearance: CGFloat { 112 }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 14) {
                Button(action: onAvatar) {
                    TodayV2Avatar(imageData: avatarData, size: 44)
                }
                .buttonStyle(LiquidPressStyle())
                .accessibilityLabel("Profile and settings")
                LiquidBatteryButton(compact: true)
                NoopCircleButton("plus", size: 48, accessibilityLabel: "Quick actions", action: onQuickActions)
                    // A popover beside the button, over the trailing page, rather than a sheet across the hinge.
                    .popover(isPresented: $quickActionsShown, attachmentAnchor: .rect(.bounds),
                             arrowEdge: .trailing) {
                        quickActions()
                            .frame(width: 360)
                            .presentationCompactAdaptation(.popover)
                            .presentationBackground { NoopSheetBackground() }
                    }
                Spacer(minLength: 0)
            }
            .padding(.top, topClearance)
            // Centred on the system tab bar below, which keeps a fixed margin to the window edge rather
            // than centring in the column: 48 pt from the edge to its middle.
            .frame(width: DuoSideColumn.tabBarAxisFromEdge * 2)
        }
        .ignoresSafeArea()
    }
}

/// Reports the size and safe-area insets of the window it is in, each time they change. The Duo's pose
/// changes the window (466 x 678 pt closed, 951 x 669 open), so this is how the shell learns of a fold.
private struct DuoWindowProbe: UIViewRepresentable {
    var onChange: (CGSize, UIEdgeInsets) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
    }

    final class ProbeView: UIView {
        var onChange: ((CGSize, UIEdgeInsets) -> Void)?
        private var reported: (size: CGSize, insets: UIEdgeInsets)?

        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); report() }

        private func report() {
            guard let window else { return }
            let size = window.bounds.size
            let insets = window.safeAreaInsets
            if let reported, reported.size == size, reported.insets == insets { return }
            reported = (size, insets)
            // Out of the layout pass: the shell's state change re-lays this view out.
            DispatchQueue.main.async { [weak self] in self?.onChange?(size, insets) }
        }
    }
}

/// The chrome every screen presented in its own sheet stack shares (the quick actions, Devices, the v5
/// pillars): the black v2 ground and an ink Done.
///
/// The redesigned screens hide the system bar and draw their own back circle, which dismisses the sheet;
/// hiding the bar hides this Done with it, so such a screen never shows two close controls. The Done is
/// only seen on a screen that keeps the bar (the exhaustive-switch fallbacks), which would otherwise have
/// no way out. #1027: the bar background stays hidden so a full-bleed sky runs edge-to-edge under it
/// instead of an opaque status-bar band clipping the top on scroll.
private struct SheetScreenChrome: ViewModifier {
    let onDone: () -> Void

    func body(content: Content) -> some View {
        content
            .background(NoopVisualStyle.canvas.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onDone)
                        .font(StrandFont.medium(15))
                        .foregroundStyle(StrandPalette.textPrimary)
                }
            }
    }
}

#endif

/// #1841: apply the iOS 26 tab-bar minimise behaviour, doing nothing on older systems.
///
/// The availability branch is deliberately the ONLY branch. `RootTabView` already documents what happens
/// when a condition that flips at runtime wraps this `TabView`: #519 put two states in separate
/// `_ConditionalContent` branches, and every navigation rebuilt the whole subtree, resetting `@State`
/// inside the tab roots — scroll offsets, chart ranges, expanded sections.
///
/// So the preference must NOT select between branches. It selects the modifier's ARGUMENT, while the
/// availability check — fixed for the life of the process — is what picks a branch. Toggling the setting
/// changes a value, never the view's identity.
extension View {
    @ViewBuilder
    func noopTabBarAutoHide(_ enabled: Bool) -> some View {
        if #available(iOS 26.0, *) {
            // `.onScrollDown` minimises to a pill on downward scroll; `.never` pins it fully visible.
            self.tabBarMinimizeBehavior(enabled ? .onScrollDown : .never)
        } else {
            self
        }
    }
}
