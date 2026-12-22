// lib/screens/home_screen.dart
//
// CHANGES:
// ✅ Removed LanguageFab (language toggle already in UniversalAppBar)
// ✅ Everything else preserved

import 'dart:ui';
import 'package:flutter/material.dart';
import '../main.dart';
import '../widgets/bottom_nav_gap.dart';
import '../widgets/nav_bar_style.dart';
import '../utils/app_tabs.dart';
import '../services/local_db.dart';
import '../services/sync_service.dart';
import '../services/admin_master_data.dart';
import '../services/plant_scope.dart';
import '../services/scan_jobs.dart';
import '../services/notification_service.dart';
import '../services/mamr_service.dart';
import '../services/spi_service.dart';
import 'spi_dashboard.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'login_screen.dart';
import 'home_tab.dart';
import 'ai_scan_tab.dart';
import 'near_miss_tab.dart';
import 'sop_scan_screen.dart';
import 'chat_tab.dart';
import 'reports_tab.dart';
import '../widgets/universal_app_bar.dart';
import '../widgets/safe_backdrop_filter.dart';
import '../services/device_permissions.dart';
import 'my_profile_screen.dart' show currentUserRevision;

class HomeScreen extends StatefulWidget {
  final VoidCallback toggleTheme;
  const HomeScreen({super.key, required this.toggleTheme});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  int _tabIndex = 0;
  Map<String, dynamic>? _user;
  late AnimationController _tabAnim;

  @override
  void initState() {
    super.initState();
    _tabAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 200));
    _loadUser();
    // This screen had no revision listener, because nothing it drew depended on
    // admin master data. The SOP Scan release flag does, and an admin who flips
    // the toggle should not have to restart the app to see the effect.
    AdminMasterData.revision.addListener(_onMasterDataChanged);
    // ★ 2026-10-30: My Profile edits refresh the copy this shell hands out.
    currentUserRevision.addListener(_reloadUser);
    // ★ 2026-12-22: MAMR appears only once the admin has uploaded the MAMR
    // list for this user's plant/unit. An upload arriving by pull or realtime
    // bumps MamrService.revision; the visibility notifier then flips and the
    // nav bar gains (or loses) the tab without a restart.
    MamrService.revision.addListener(_refreshMamrVisibility);
    MamrService.visibleForCurrentUser.addListener(_onMasterDataChanged);
  }

  void _refreshMamrVisibility() {
    MamrService.refreshVisibility(_user).catchError((_) => false);
  }

  Future<void> _reloadUser() async {
    final u = await LocalDB.getCurrentUser();
    if (mounted) setState(() => _user = u);
    _refreshMamrVisibility();
  }

  @override
  void dispose() {
    AdminMasterData.revision.removeListener(_onMasterDataChanged);
    currentUserRevision.removeListener(_reloadUser);
    MamrService.revision.removeListener(_refreshMamrVisibility);
    MamrService.visibleForCurrentUser.removeListener(_onMasterDataChanged);
    _tabAnim.dispose();
    super.dispose();
  }

  /// Rebuild when admin settings change, and step off a tab that just vanished.
  ///
  /// The clamp matters: if the flag is switched off while a normal user is
  /// standing on the SOP tab, the tab stops being reachable but `_tabIndex` still
  /// points at it. Leaving that alone would show a body with no matching entry in
  /// the nav bar — a screen the user cannot navigate away from by tapping the tab
  /// they are already on, since _changeTab ignores `i == _tabIndex`.
  void _onMasterDataChanged() {
    if (!mounted) return;
    setState(() {
      if (!_visibleTabs.contains(_tabIndex)) _tabIndex = AppTabs.home;
    });
  }

  /// True when this user may see the SOP/SMP Scan tab.
  ///
  /// Two ways in, and the admin one is deliberately independent of the flag: the
  /// admin has to be able to exercise the feature in production, against real
  /// plant documents, BEFORE releasing it — which is the whole reason the flag
  /// exists. If the flag hid it from admins too, the only way to test would be to
  /// release it to everyone first.
  ///
  /// Synchronous on purpose. Both halves must be readable inside build(): the nav
  /// bar is rebuilt every frame, and an awaited check would render the tab and
  /// then remove it, which for a normal user means a tab they can tap.
  ///
  /// `_user` is null on the first frame (loaded async in [_loadUser]), so an admin
  /// sees the tab appear a frame late rather than a normal user seeing it appear
  /// and then vanish. That is the safe direction of the two.
  bool get _canSeeSopScan {
    if (AdminMasterData.sopScanTabVisibleSync) return true;
    final u = _user;
    // PlantScope.isAdminUser, not a fourth hand-rolled copy: `isAdmin` is stored
    // as a real bool when seeded and as the STRING 'true'/'false' at registration
    // and when toggled, so `u['isAdmin'] == true` silently fails for most users.
    return u != null && PlantScope.isAdminUser(u);
  }

  /// Canonical [AppTabs] indices that are currently on the nav bar, in order.
  ///
  /// The indices stay canonical — this list filters which are DRAWN, it does not
  /// renumber them. `AppTabs.askAi` is 4 and `AppTabs.reports` is 5 whether or not
  /// SOP Scan is showing, so the nine `onTabChange(AppTabs.x)` call sites in
  /// home_tab.dart and dashboard_tab.dart keep working untouched. Renumbering
  /// instead would make `tabs[5]` a RangeError with five visible tabs, and would
  /// also break `KeyedSubtree(key: ValueKey(...))` below: AnimatedSwitcher would
  /// see an unchanged key for a changed meaning and refuse to swap the child.
  List<int> get _visibleTabs => [
        AppTabs.home,
        // ★ 2026-12-22 (round 2): the AI Hazard Scan is for everyone; only its
        // MAMR section is gated (inside AIScanTab).
        AppTabs.aiScan,
        AppTabs.nearMiss,
        if (_canSeeSopScan) AppTabs.sopScan,
        AppTabs.askAi,
        AppTabs.reports,
      ];

  Future<void> _loadUser() async {
    final u = await LocalDB.getCurrentUser();
    if (mounted) setState(() => _user = u);
    _refreshMamrVisibility();
    // ★ 2026-11-04: no post-login permission sheet any more (it made every
    // permission ask twice: our sheet, then the browser / phone prompt). The
    // device asks once, the first time camera / mic / GPS is used. Only the
    // user's My Profile switches are loaded here; no prompt.
    final uname = (u?['username'] ?? u?['pno'] ?? '').toString();
    _openSpiLinkIfRequested(u);
    DevicePermissions.loadFor(uname);
    // ★ 2026-10-27: register this phone for push (Android only; no-op
    // elsewhere) so an MAMR declaration can reach it with the app closed.
    NotificationService.startForUser(u);
    // Warm the shared data for the tabs that don't sync themselves (AI Scan,
    // Near Miss, Reports). Throttled and coalesced inside fullSync, so this and
    // HomeTab's own call cost one round-trip between them. No setState here: it
    // used to bump _syncKey, which remounted HomeTab and started a second sync.
    SyncService.fullSync().catchError((_) => <String, dynamic>{});
  }

  /// ★ 2026-12-22: the SPI page's own link (https://safetylens.in/?page=spi)
  /// opens it straight after sign-in — for admins and users given SPI testing
  /// access only.
  bool _spiLinkHandled = false;
  Future<void> _openSpiLinkIfRequested(Map<String, dynamic>? u) async {
    if (_spiLinkHandled || u == null || !SpiLink.requested) return;
    _spiLinkHandled = true;
    final admin = PlantScope.isAdminUser(u);
    final ok = admin || await SpiService.isGranted(u);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('SPI v5 (Testing) is open only to users the admin has given access.')));
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SpiHubScreen(
            actor: (u['username'] ?? '').toString(), adminMode: admin)));
  }

  Future<void> _signOut() async {
    // ★ 2026-12-22: the next person to sign in here must not inherit MAMR.
    MamrService.visibleForCurrentUser.value = false;
    // Drop any photo analysis before the session goes.
    //
    // The status overlay is mounted from MaterialApp.builder, so it sits above
    // every route — including the login screen. Without this, a failed scan's
    // banner survives sign-out and offers the NEXT user a "Try again" that
    // would re-run the previous user's photo under the previous user's plant
    // and department, with no screen left to receive the answer.
    ScanJobs.clear();
    // Stop pushes for this account reaching this phone after sign-out.
    if (!kIsWeb) NotificationService().unregister().catchError((_) {});
    await LocalDB.signOut();
    if (!mounted) return;
    Navigator.pushReplacement(
        context,
        PageRouteBuilder(
          pageBuilder: (_, a, __) =>
              LoginScreen(toggleTheme: widget.toggleTheme),
          transitionsBuilder: (_, a, __, child) =>
              FadeTransition(opacity: a, child: child),
          transitionDuration: const Duration(milliseconds: 400),
        ));
  }

  void _changeTab(int i) {
    // AppTabs.count, not a literal: the bounds check used to hard-code 5, which
    // would have silently rejected any tab added at the end.
    if (i < 0 || i >= AppTabs.count || i == _tabIndex) return;
    // Refuse a hidden tab. Filtering the nav bar is not enough on its own —
    // _changeTab is also the target of the quick-action buttons in home_tab.dart
    // and dashboard_tab.dart, and of UniversalAppBar.onHome. Gating only the
    // visible bar would leave a deep link into a feature that has not been
    // released, which is precisely what the flag is for.
    if (!_visibleTabs.contains(i)) return;
    _guardedSwitch(i);
  }

  /// Switches tabs, but asks first when it would destroy captured SOP pages.
  ///
  /// Necessary because the body below is an AnimatedSwitcher keyed by tab index:
  /// changing tabs DISPOSES the outgoing tab, and for the scan tab that throws
  /// away photographs of a printed document that the user walked out to the shop
  /// floor to take. Every other tab holds either saved data or a form that costs
  /// seconds to retype, which is why none of them needed this.
  Future<void> _guardedSwitch(int i) async {
    if (_tabIndex == AppTabs.sopScan && SopScanScreen.hasUnsavedWork.value) {
      final leave = await _confirmDiscardScan();
      if (leave != true || !mounted) return;
      // The State clears this in dispose(), but clear it here too: if the user
      // confirms and the frame has not rebuilt yet, a second fast tap would
      // otherwise raise the same dialog again.
      SopScanScreen.hasUnsavedWork.value = false;
    }
    if (!mounted) return;
    setState(() => _tabIndex = i);
  }

  Future<bool?> _confirmDiscardScan() {
    final sl = SL.of(context);
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: sl.card,
        title: Text('Discard the scanned pages?',
            style: TextStyle(
                color: sl.text1, fontSize: 14, fontWeight: FontWeight.w700)),
        content: Text(
            'You have pages that are not saved to the Knowledge Base yet. '
            'Leaving this tab discards them and you would have to photograph '
            'the document again.',
            style: TextStyle(color: sl.text3, fontSize: 12, height: 1.4)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Stay',
                style: TextStyle(color: sl.text3, fontSize: 12)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Discard',
                style: TextStyle(
                    color: sl.redText,
                    fontSize: 12,
                    fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  /// The tab actually rendered: [_tabIndex] unless it is currently hidden, in
  /// which case Home. Read-only, so it is safe to use during build — correcting
  /// `_tabIndex` itself needs a setState, which the listener does.
  int get _shownTab =>
      _visibleTabs.contains(_tabIndex) ? _tabIndex : AppTabs.home;

  @override
  Widget build(BuildContext context) {
    final sl     = SL.of(context);
    final isDark = sl.isDark;

    // Tapping the SAIL badge in any tab's app bar returns to the Home tab.
    UniversalAppBar.onHome = () {
      // Through _changeTab so the badge cannot silently discard a scan either —
      // it is the one route back to Home from inside the scan tab.
      if (mounted && _tabIndex != AppTabs.home) _changeTab(AppTabs.home);
    };

    final tabs = <Widget>[
      HomeTab(
        // STABLE KEY. This was ValueKey('home_$_syncKey'), bumped when the
        // sync below finished, which destroyed and rebuilt the whole tab just to
        // repaint numbers, re-running its initState sync. (It is still rebuilt
        // on every bottom-nav switch by the AnimatedSwitcher below, so this does
        // not preserve scroll position across tabs — it removes the second sync
        // at startup; the throttle in fullSync is what makes navigation cheap.)
        // HomeTab listens to RealtimeSync.incidentsRevision and
        // AdminMasterData.revision, and SyncService.fullSync now bumps the
        // former on completion, so it refreshes itself in place.
        key: const ValueKey('home'),
        user: _user,
        toggleTheme: widget.toggleTheme,
        onSignOut: _signOut,
        isDark: isDark,
        onTabChange: _changeTab,
      ),
      AIScanTab(
        user: _user,
        toggleTheme: widget.toggleTheme,
        onSignOut: _signOut,
        isDark: isDark,
      ),
      NearMissTab(
        user: _user,
        toggleTheme: widget.toggleTheme,
        onSignOut: _signOut,
        isDark: isDark,
      ),
      // Index 3 — between Near Miss and Ask AI. Adding it here shifted Ask AI to
      // 4 and Reports to 5; the onTabChange(n) call sites in home_tab.dart and
      // dashboard_tab.dart were updated to match.
      //
      // STAYS IN THE LIST even when the tab is hidden, so every index below it
      // keeps its value. Visibility is decided by _visibleTabs, which filters the
      // nav bar; this list is indexed by canonical AppTabs constants and must
      // remain AppTabs.count long. Removing this entry conditionally is the
      // tempting version and it makes tabs[AppTabs.reports] throw.
      SopScanScreen(
        user: _user,
        toggleTheme: widget.toggleTheme,
        onSignOut: _signOut,
        isDark: isDark,
        isTab: true,
      ),
      ChatTab(
        user: _user,
        toggleTheme: widget.toggleTheme,
        onSignOut: _signOut,
        isDark: isDark,
      ),
      ReportsTab(
        user: _user,
        toggleTheme: widget.toggleTheme,
        onSignOut: _signOut,
        isDark: isDark,
      ),
    ];

    return Scaffold(
      extendBody: true,
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: sl.bgGradient,
          ),
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: KeyedSubtree(
            // _shownTab, not _tabIndex. The listener clamps on the events it can
            // see, but the flag can also change underneath this build: the
            // backend pull in AdminMasterData.syncFromBackend writes the snapshot
            // directly, and `_user` arrives a frame after the first paint. This
            // makes the body agree with the nav bar unconditionally, so there is
            // no ordering of those events that renders a tab the user has no
            // button for.
            key: ValueKey(_shownTab),
            child: tabs[_shownTab],
          ),
        ),
      ),
      bottomNavigationBar: _bottomNav(sl),
    );
  }

  Widget _bottomNav(SL sl) {
    // Indexed by canonical AppTabs value, exactly like `tabs` in build(). The
    // rendered Row below walks _visibleTabs and looks each one up here, so a
    // hidden tab costs a list entry and nothing else.
    final items = [
      _NavItem(Icons.home_outlined,             Icons.home_rounded,             'Home'),
      // MAMR — My Area My Responsibility. Same slot (AppTabs.aiScan) and the
      // same photo-analysis screen, now tagged to an area of the plant.
      // Labelled MAMR only for users with MAMR access; everyone else gets the
      // plain AI Hazard Scan in the same slot.
      MamrService.visibleForCurrentUser.value
          ? _NavItem(Icons.place_outlined, Icons.place_rounded, 'MAMR')
          : _NavItem(Icons.document_scanner_outlined,
              Icons.document_scanner_rounded, 'AI Scan'),
      _NavItem(Icons.warning_amber_outlined,    Icons.warning_amber_rounded,    'Near Miss'),
      // menu_book, not document_scanner: AI Scan already owns the scanner glyph
      // and at 22px the two are near-identical. An SOP is the rule book, so the
      // book reads correctly and stays distinct. Avoid qr_code_scanner — it
      // promises QR codes, which this does not do.
      // 'SOP' not 'SOP Scan'. This was the longest label on a six-tab bar and it
      // was the sole reason every label sat at 9px, below the repo's own floor.
      // Shortening one word bought all six labels 11px — see the nav label style
      // below and UI_UX_AUDIT.md §B.
      _NavItem(Icons.menu_book_outlined,        Icons.menu_book_rounded,        'SOP'),
      _NavItem(Icons.chat_bubble_outline_rounded, Icons.chat_bubble_rounded,    'Ask AI'),
      _NavItem(Icons.bar_chart_outlined,        Icons.bar_chart_rounded,        'Reports'),
    ];

    return ClipRRect(
      child: SafeBackdropFilter(
        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          decoration: NavBarStyle.decoration(sl),
          child: SafeArea(
            child: SizedBox(
              height: BottomNavGap.barHeight,
              child: Row(
                // Walks the VISIBLE tabs, not 0..items.length. `slot` is the
                // position in the bar and `i` is the canonical AppTabs index —
                // they are equal only until a tab is hidden, and every use below
                // wants `i`. Using the loop variable directly is the bug this
                // shape exists to prevent: it would highlight and open the tab
                // sitting one place to the left of the one tapped.
                children: _visibleTabs.map((i) {
                  final sel  = _shownTab == i;
                  final item = items[i];
                  return Expanded(
                    // Semantics, because a screen reader otherwise announces six
                    // unlabelled tap regions with no indication of which is open.
                    child: Semantics(
                      label: item.label,
                      selected: sel,
                      button: true,
                      container: true,
                      child: InkResponse(
                      // _changeTab, not a bare setState: this is the path the
                      // unsaved-scan guard has to cover, and it is the one users
                      // actually tap.
                      onTap: () => _changeTab(i),
                      containedInkWell: true,
                      highlightShape: BoxShape.rectangle,
                      // Was GestureDetector(behavior: opaque): correct 60px hit
                      // area but ZERO tap feedback. Paired with the 250ms
                      // AnimatedSwitcher on tab content, a gloved user could not
                      // tell a tap had registered and would tap again. Ink gives
                      // the confirmation; the hit area is unchanged.
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            // Was horizontal 14, which made the selected pill
                            // 50px wide. At six tabs a 320px screen gives each
                            // tab 53px, so the pill had 3px of clearance and
                            // would overflow the moment anything else grew.
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: NavBarStyle.pill(sl, sel),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Icon(
                              sel ? item.activeIcon : item.icon,
                              size: 22,
                              // sl.accentText, NOT bare AppColors.accent. This
                              // sits on the dark indigo nav gradient, where
                              // accent measures ~2.8:1 — the most-looked-at
                              // control in the app was its least readable one.
                              color: NavBarStyle.icon(sl, sel),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            item.label,
                            maxLines: 1,
                            // ellipsis, not visible+softWrap:false. The old pair
                            // let a label paint over its neighbours at textScale
                            // 1.3+ instead of truncating.
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              // 11px = SLText.minBadge. Previously 9px, which was
                              // below the repo's own floor and existed only to fit
                              // the word "Scan" in "SOP Scan"; that label is now
                              // "SOP", so all six fit at a readable size. Arm's
                              // length in poor light with gloves is the design
                              // target — 9px does not clear it.
                              fontSize: SLText.minBadge,
                              fontWeight: sel
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: NavBarStyle.label(sl, sel),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ),
                  );
                  // .toList() is required: Row.children is List<Widget> and
                  // Iterable.map returns an Iterable. List.generate returned a
                  // List, so this was not needed before.
                }).toList(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  final IconData icon, activeIcon;
  final String label;
  const _NavItem(this.icon, this.activeIcon, this.label);
}
