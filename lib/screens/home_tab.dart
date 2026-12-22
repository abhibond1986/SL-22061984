// lib/screens/home_tab.dart
// Glass-morphism Home screen with infographics, charts, quick actions, and
// safety statistics. Uses I18n for full Hindi/English support.
//
// ✅ Daily safety-quote bar is an opaque amber → orange → red sunset gradient
//    (SAIL theme) with a soft red glow + subtle text shadow for legibility.
// ✅ Admin shield pill in the hero top-right opens the Command Centre.
//    Visible only when widget.user?['isAdmin'] is true.
// ✅ WSA-13 Bar Chart added to dashboard

import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import '../main.dart' show AppColors, SL;
import '../widgets/content_width.dart';
import '../utils/app_tabs.dart';
import '../services/local_db.dart';
import '../services/admin_master_data.dart';
import '../services/plant_scope.dart';
import '../services/sync_service.dart';
import '../services/i18n.dart';
import '../services/realtime_sync.dart';
import '../services/assignment_inbox.dart';
import 'reports_tab.dart';
import 'admin_screen.dart';
import 'doc_qa_screen.dart';
import 'incident_detail_screen.dart';
import '../widgets/universal_app_bar.dart';
import '../widgets/wsa_bar_chart.dart';
import '../widgets/my_assignments_card.dart';
import '../services/spi_service.dart';
import 'admin/spi_panel.dart';
import 'spi_dashboard.dart';
import '../widgets/mamr_home_card.dart';
import '../services/mamr_service.dart';
import '../services/assignment_notifications.dart';
import '../widgets/mamr_declaration_dialog.dart';
import '../widgets/bottom_nav_gap.dart';
import '../widgets/safe_backdrop_filter.dart';

class HomeTab extends StatefulWidget {
  final Map<String, dynamic>? user;
  final VoidCallback toggleTheme;
  final VoidCallback onSignOut;
  final bool isDark;
  final void Function(int tabIndex) onTabChange;

  const HomeTab({
    super.key,
    required this.user,
    required this.toggleTheme,
    required this.onSignOut,
    required this.isDark,
    required this.onTabChange,
  });

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  List<Map<String, dynamic>> _incidents = [];
  bool _loading = true;
  // Active canonical plant list (admin-editable) for name normalization.
  List<Map<String, String>> _plantDefs = AdminMasterData.sailPlants;
  // Statuses counted as "still open", derived from the admin's status list so
  // adding a workflow stage doesn't silently exclude those incidents.
  Set<String> _openStatuses =
      AdminMasterData.openStatusesFrom(AdminMasterData.defaultStatuses);
  // Full status ladder, used to attribute a blank status to the admin's FIRST
  // stage instead of a literal 'OPEN'.
  List<String> _statuses = List<String>.from(AdminMasterData.defaultStatuses);
  // The closing status — the last rung of the admin's ladder, not 'CLOSED'.
  String _closedStatus = 'CLOSED';
  /// Which plant's data this landing screen may show. Every stat below used to
  /// be computed over ALL incidents with no plant filter, so a plant user's
  /// "home" numbers were really SAIL-wide.
  PlantScope _scope = const PlantScope(plant: '', seesAllPlants: false);

  /// Investigations handed to this user, plus progress on reports they filed.
  /// Derived in [_loadLocalOnly] — see AssignmentInbox for why none of this is
  /// stored anywhere.
  List<AssignmentItem> _assignments = [];

  /// Seen-keys that are new to this user. Resolved ONCE per session and then
  /// left alone: if it were recomputed on every load, the realtime listener
  /// would clear the NEW flag within a second of it appearing.
  Set<String> _unseenAssignments = {};
  bool _unseenResolved = false;

  @override
  void initState() {
    super.initState();
    I18n.instance.addListener(_rebuild);
    _load();
    RealtimeSync.incidentsRevision.addListener(_onRealtime);
    AdminMasterData.revision.addListener(_onRealtime);
    MamrService.revision.addListener(_loadMyMamrArea);
    _loadSpiAccess();
    // ★ 2026-12-22: the MAMR shortcut and card follow the visibility rule
    // (hidden until the admin uploads this user's plant list).
    MamrService.visibleForCurrentUser.addListener(_rebuild);
    _loadMyMamrArea();
    // ★ 2026-10-27: "You are the MAMR of this area" popup for declarations
    // the person has not acknowledged yet (e.g. uploaded while they were
    // logged out). Live arrivals are popped by the bell instead.
    AssignmentNotifications.start();
    AssignmentNotifications.state.addListener(_maybeShowDeclarations);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _maybeShowDeclarations());
  }

  void _maybeShowDeclarations() {
    if (!mounted) return;
    final s = AssignmentNotifications.state.value;
    final pending = s.unreadDeclarations;
    if (pending.isEmpty) return;
    // Only when Home is the visible tab and nothing is pushed over it.
    if (!TickerMode.of(context)) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    showMamrDeclarationDialog(context, pending);
  }

  /// Area(s) the user is responsible for, shown in the hero after the plant:
  /// "DGM  ASP, MAMR: Pit Side, LF #1, VAD, MS Bay".
  String _myMamrArea = '';
  Future<void> _loadMyMamrArea() async {
    try {
      final u = widget.user;
      final code = await MamrService.userPlantCode(u);
      if (code.isEmpty) return;
      final reg = await MamrService.getRegister(code);
      final ids = AssignmentInbox.identities(u);
      final mobile = u?['mobile']?.toString() ?? '';
      final names = reg.activeAreas
          .where((a) => MamrObs.ownsArea(a, ids, mobile))
          .map((a) => a.area)
          .join(' / ');
      if (mounted && names != _myMamrArea) setState(() => _myMamrArea = names);
    } catch (_) {}
  }

  @override
  void dispose() {
    MamrService.revision.removeListener(_loadMyMamrArea);
    MamrService.visibleForCurrentUser.removeListener(_rebuild);
    AssignmentNotifications.state.removeListener(_maybeShowDeclarations);
    I18n.instance.removeListener(_rebuild);
    RealtimeSync.incidentsRevision.removeListener(_onRealtime);
    AdminMasterData.revision.removeListener(_onRealtime);
    super.dispose();
  }

  void _onRealtime() {
    if (mounted) _loadLocalOnly();
  }

  /// Refresh from the local cache only (realtime already updated LocalDB) —
  /// avoids a redundant fullSync round-trip on every live change.
  Future<void> _loadLocalOnly() async {
    // Guards against out-of-order completion. One sync bumps AdminMasterData
    // .revision once per master-data list it writes (six) plus incidentsRevision
    // once, and _onRealtime answers each, so seven of these can be in flight
    // together. Whichever finishes last used to win regardless of which started
    // last; now a superseded load discards its result.
    final gen = ++_loadGen;
    // Re-resolve the scope on every reload: the admin can change a user's plant
    // (or admin flag) live, and a stale scope would keep the old visibility.
    final scope = await PlantScope.forUser();
    // Scope at the source so no stat, chart or activity row below can reach
    // another plant's records.
    final allInc = await LocalDB.getIncidents();
    final inc = await scope.filterIncidents(allInc);
    final plants = await AdminMasterData.getPlants();
    final openStatuses = await AdminMasterData.getOpenStatuses();
    final statuses = await AdminMasterData.getStatuses();
    final closed = await AdminMasterData.lastStatus();

    // Built from the UNSCOPED list on purpose, and this is the only thing on
    // this screen that is. Both filters inside build() are "this record is about
    // me": a case assigned to me, or a report I filed. A job you have been given
    // but cannot open is not a job, and a plant-locked user assigned a case from
    // a neighbouring unit would otherwise be accountable for work that is
    // invisible to them. It widens nothing else — an incident that is neither
    // assigned to you nor reported by you can never appear here.
    final assignments = AssignmentInbox.build(
      user: widget.user,
      incidents: allInc,
      openStatuses: openStatuses,
      ladder: statuses,
    );

    if (!mounted || gen != _loadGen) return;
    setState(() {
      _scope = scope;
      _incidents = inc;
      _assignments = assignments;
      _plantDefs = plants;
      _openStatuses = openStatuses;
      _statuses = statuses;
      _closedStatus = closed.toUpperCase();
      _loading = false;
    });

    await _resolveUnseenAssignments();
  }

  /// Work out which assignments are new, once, then remember that they have been
  /// shown so the next session does not flag them again.
  ///
  /// Marked seen immediately rather than on tap: the point of NEW is "this
  /// arrived since you last looked", and the user has now looked. Marking on tap
  /// would keep flagging an assignment the user has consciously decided to deal
  /// with later.
  Future<void> _resolveUnseenAssignments() async {
    if (_unseenResolved || _assignments.isEmpty) return;
    _unseenResolved = true;
    final fresh = await AssignmentInbox.unseen(widget.user, _assignments);
    await AssignmentInbox.markSeen(widget.user, _assignments);
    if (!mounted || fresh.isEmpty) return;
    setState(() => _unseenAssignments = fresh);
  }

  /// Open an assigned case, then reload so a status change made in there is
  /// reflected on the card the user comes back to.
  Future<void> _openAssignment(Map<String, dynamic> incident) async {
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => IncidentDetailScreen(incident: incident)));
    if (!mounted) return;
    await _loadLocalOnly();
  }

  /// See [_loadLocalOnly] — sequence number for in-flight local reloads.
  int _loadGen = 0;

  void _rebuild() { if (mounted) setState(() {}); }

  bool _spiGranted = false;
  Future<void> _loadSpiAccess() async {
    final g = await SpiService.isGranted(widget.user).catchError((_) => false);
    if (mounted && g != _spiGranted) setState(() => _spiGranted = g);
  }

  Widget _spiCard(SL sl) => _actionCard(sl,
      icon: Icons.speed_rounded,
      label: 'SPI v5 (Testing)',
      color: const Color(0xFF1D4ED8),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => SpiHubScreen(
              actor: widget.user?['username']?.toString() ?? '',
              adminMode: _isAdmin()))));

  /// Refresh this screen.
  ///
  /// CACHE FIRST, NETWORK SECOND. This used to await fullSync() before its first
  /// setState, so `_loading` stayed true — a spinner, or a wall of zeros — for as
  /// long as the backend took, up to the full 12s timeout, on every single visit
  /// to the Home tab. The cached numbers were sitting in LocalDB the whole time.
  /// Now they are painted immediately and the sync result lands on top when it
  /// arrives.
  ///
  /// [force] is passed through to [SyncService.fullSync]: false for the
  /// initState call (which happens on every tab switch and should reuse a recent
  /// sync), true for pull-to-refresh, where the user is explicitly asking the
  /// network to be consulted.
  Future<void> _load({bool force = false}) async {
    // Paint what we already have. Cheap — all local reads.
    await _loadLocalOnly();

    // Then reconcile with the backend. Bounded so a slow network can't hang the
    // refresh; the screen is already usable either way.
    try {
      await SyncService.fullSync(force: force)
          .timeout(const Duration(seconds: 12), onTimeout: () => <String, dynamic>{});
    } catch (_) {}
    if (!mounted) return;
    // Re-read from LocalDB, which the sync has just rewritten. This was a
    // duplicated copy of _loadLocalOnly's six reads and setState; collapsed so
    // the two paths cannot drift (and so the generation guard covers both).
    await _loadLocalOnly();
  }

  /// True for admin users. Accepts boolean, 'true', or 'TRUE' string forms.
  bool _isAdmin() {
    final v = widget.user?['isAdmin'];
    if (v is bool) return v;
    return v?.toString().toLowerCase() == 'true';
  }

  void _openAdminPanel() {
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => const AdminScreen()));
  }

  // ── COMPUTED STATS ─────────────────────────────────────────────
  /// A blank status counts as the FIRST status in the admin's ladder, not a
  /// literal 'OPEN' — renaming that stage otherwise leaves those records
  /// uncounted in every bucket.
  String _statusOf(Map<String, dynamic> i) {
    final s = i['status']?.toString().trim().toUpperCase() ?? '';
    if (s.isNotEmpty) return s;
    return _statuses.isEmpty ? '' : _statuses.first.trim().toUpperCase();
  }

  int get _total    => _incidents.length;
  int get _open     => _incidents.where((i) {
    final s = _statusOf(i);
    if (s.isEmpty) return _openStatuses.isNotEmpty;
    return _openStatuses.contains(s);
  }).length;
  // Closed-ness comes from the admin's closing status, not a literal 'CLOSED',
  // so renaming the final stage doesn't zero this card.
  int get _closed   => _incidents.where((i) =>
      _closedStatus.isNotEmpty && _statusOf(i) == _closedStatus).length;
  int get _critical => _incidents.where((i) =>
      i['severity']?.toString().toUpperCase() == 'CRITICAL').length;

  int get _thisWeek {
    final cutoff = DateTime.now().subtract(const Duration(days: 7));
    return _incidents.where((i) {
      final d = DateTime.tryParse(i['date']?.toString() ?? '');
      return d != null && d.isAfter(cutoff);
    }).length;
  }

  /// Days since the most recent critical case (LTI proxy)
  int get _daysSinceLTI {
    final crits = _incidents.where((i) =>
        i['severity']?.toString().toUpperCase() == 'CRITICAL').toList();
    if (crits.isEmpty) return 365;
    crits.sort((a, b) =>
        (b['date']?.toString() ?? '').compareTo(a['date']?.toString() ?? ''));
    final last = DateTime.tryParse(crits.first['date']?.toString() ?? '');
    if (last == null) return 365;
    return DateTime.now().difference(last).inDays;
  }

  /// 0-100 safety score (higher = better)
  int get _safetyScore {
    if (_total == 0) return 100;
    final critPenalty = (_critical / _total) * 60;
    final openPenalty = (_open / _total) * 25;
    return (100 - critPenalty - openPenalty).clamp(0, 100).round();
  }

  /// 10 motivational safety quotes — rotate by day of year
  static const List<String> _safetyQuotes = [
    'Safety isn\'t expensive, it\'s priceless.',
    'सुरक्षा सबकी ज़िम्मेदारी, लापरवाही सबकी हानि।',
    'A safe worker is a smart worker. Take a moment, save a life.',
    'जो जागे, सो सुरक्षित। चूके, तो दुर्घटना।',
    'Zero harm is not a goal — it is the only acceptable result.',
    'Stop. Think. Act. Every shift, every task, every time.',
    'सुरक्षा पहले — कार्य बाद में।',
    'The best safety device is a careful worker who follows the procedure.',
    'सावधानी हटी, दुर्घटना घटी।',
    'Your family is waiting at home. Come back safe.',
  ];

  String get _todaysQuote {
    final dayOfYear = DateTime.now().difference(
        DateTime(DateTime.now().year, 1, 1)).inDays;
    return _safetyQuotes[dayOfYear % _safetyQuotes.length];
  }

  /// Helper — match incidents to the current user via name or pno
  bool _isMyIncident(Map<String, dynamic> i) {
    final myName = (widget.user?['name']?.toString() ?? '').trim().toLowerCase();
    final myPno  = (widget.user?['pno']?.toString()  ?? '').trim().toLowerCase();
    final reportedBy = (i['reportedBy']?.toString()    ?? '').trim().toLowerCase();
    final reportedPno = (i['reportedByPno']?.toString() ?? '').trim().toLowerCase();
    if (myName.isEmpty && myPno.isEmpty) return false;
    if (myPno.isNotEmpty && reportedPno == myPno) return true;
    if (myName.isNotEmpty && reportedBy == myName) return true;
    return false;
  }

  /// My own AI scans count
  int get _myAiScans => _incidents.where((i) =>
      _isMyIncident(i) &&
      (i['type']?.toString().toUpperCase() ?? '') == 'AI_SCAN').length;

  /// My own Near Miss reports count
  int get _myNearMiss => _incidents.where((i) =>
      _isMyIncident(i) &&
      (i['type']?.toString().toUpperCase() ?? '') == 'NEAR_MISS').length;

  /// Hazard counts per plant (top 5), grouped by canonical plant name.
  List<MapEntry<String, int>> get _byPlant {
    final m = <String, int>{};
    for (final i in _incidents) {
      final p = AdminMasterData.canonicalPlantFrom(
          i['plant']?.toString() ?? '', _plantDefs);
      if (p.isEmpty) continue;
      m[p] = (m[p] ?? 0) + 1;
    }
    final list = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return list.take(5).toList();
  }

  /// Last 7 days incident counts
  List<int> get _weeklyTrend {
    final result = List<int>.filled(7, 0);
    final now = DateTime.now();
    for (final i in _incidents) {
      final d = DateTime.tryParse(i['date']?.toString() ?? '');
      if (d == null) continue;
      final diff = now.difference(d).inDays;
      if (diff >= 0 && diff < 7) result[6 - diff]++;
    }
    return result;
  }

  String get _greetingKey {
    final h = DateTime.now().hour;
    if (h < 12) return 'home.greeting.morning';
    if (h < 18) return 'home.greeting.afternoon';
    return 'home.greeting.evening';
  }

  // ── BUILD ─────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    final firstName = (widget.user?['name']?.toString() ?? 'User').split(' ').first;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: UniversalAppBar(
        title: I18n.t('app.name'),
        subtitle: I18n.t('app.tagline'),
        user: widget.user,
        toggleTheme: widget.toggleTheme,
        onSignOut: widget.onSignOut,
        isDark: widget.isDark,
      ),
      body: _loading
        ? Center(child: CircularProgressIndicator(color: AppColors.accent))
        // An unresolved scope is reported, not silently widened to all plants.
        : _scope.problem != null
        ? Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text(_scope.problem!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: sl.text3, fontSize: 13, height: 1.5)),
            ),
          )
        : RefreshIndicator(
            // A deliberate user gesture, so it bypasses the sync throttle.
            onRefresh: () => _load(force: true),
            color: AppColors.accent,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              child: Column(children: [
                // The hero stays full-bleed — its gradient is meant to run to
                // the window edges — so the cap starts BELOW it. Its own text is
                // capped separately inside _heroSection.
                _heroSection(sl, firstName),
                ContentWidth(child: Column(children: [
                  const SizedBox(height: 16),
                  // MAMR — My Area My Responsibility: the user's own area(s)
                  // first, then the plant's full area list. Top of Home because
                  // it is the reason most users open the app now.
                  if (MamrService.visibleForCurrentUser.value)
                    MamrHomeCard(
                      user: widget.user,
                      incidents: _incidents,
                      onReport: () => widget.onTabChange(AppTabs.aiScan),
                    ),
                  // Above the stats: this is the one thing on the home screen that
                  // is addressed to the person reading it. Renders nothing at all
                  // when they have no assignments, so it costs non-investigators
                  // no vertical space. The padding matches _statsGrid so the card
                  // lines up with the tiles below it.
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: MyAssignmentsCard(
                      items: _assignments,
                      unseen: _unseenAssignments,
                      onOpen: _openAssignment,
                    ),
                  ),
                  _statsGrid(sl),
                  const SizedBox(height: 18),
                  _safetyScoreCard(sl),
                  const SizedBox(height: 18),
                  // ✅ WSA-13 Bar Chart with plant filter
                  const WsaBarChart(),
                  const SizedBox(height: 18),
                  _quickActionsGrid(sl),
                  // ★ 2026-12-22: SPI v5 testing, for users the admin chose.
                  if (_spiGranted)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                      child: _spiCard(sl)),
                  const SizedBox(height: 18),
                  _weeklyTrendCard(sl),
                  const SizedBox(height: 18),
                  // "Top 5 plants" compares plants against each other, which is
                  // meaningless once the data is scoped to one plant — it would
                  // render a single full-width bar. Admins keep the comparison.
                  if (!_scope.isLocked) ...[
                    _topPlantsCard(sl),
                    const SizedBox(height: 18),
                  ],
                  _recentActivity(sl),
                  // NOT a fixed spacer: the shell builds its Scaffold with
                  // `extendBody: true` so this column scrolls *behind* the frosted
                  // nav bar. A flat 24 left the final Recent Activity row sitting
                  // under the bar — visible but unreadable. BottomNavGap measures
                  // the bar (60 + gesture inset) instead of guessing.
                  const BottomNavGap(),
                ])),
              ]),
            )),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  //  HERO — gradient + greeting + days since LTI
  // ═══════════════════════════════════════════════════════════════
  Widget _heroSection(SL sl, String firstName) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 26),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [
            Color(0xFF2C3A66),  // deep steel indigo
            Color(0xFF4F5BD5),  // steel indigo (primary)
            Color(0xFF0EA5B5),  // industrial teal
          ],
          stops: [0.0, 0.6, 1.0],
        )),
      // The gradient Container above stays full-bleed; only the hero's CONTENT
      // is capped, so on a wide browser the greeting and the ADMIN pill aren't
      // flung to opposite ends of a 1920px row.
      child: ContentWidth(child: Stack(children: [
        // Decorative blurred circles
        Positioned(top: -30, right: -20,
          child: _glow(80, Colors.white.withOpacity(0.18))),
        Positioned(bottom: -40, left: -30,
          child: _glow(120, Colors.white.withOpacity(0.12))),

        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // Greeting row — with ADMIN shield pill on the right for admins only
          Row(children: [
            const Icon(Icons.waving_hand_rounded,
                color: Colors.white, size: 18),
            const SizedBox(width: 8),
            Text(I18n.t(_greetingKey),
                style: const TextStyle(color: Colors.white70, fontSize: 13,
                    fontWeight: FontWeight.w500)),
            const Spacer(),
            if (_isAdmin())
              GestureDetector(
                onTap: _openAdminPanel,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft, end: Alignment.bottomRight,
                      colors: [Color(0xFFD97706), Color(0xFFB45309)]),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: Colors.white.withOpacity(0.4), width: 1),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFFB45309).withOpacity(0.45),
                        blurRadius: 10,
                        offset: const Offset(0, 2)),
                    ],
                  ),
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.shield_moon_rounded,
                        color: Colors.white, size: 14),
                    SizedBox(width: 5),
                    Text('ADMIN',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8)),
                  ]),
                ),
              ),
          ]),
          const SizedBox(height: 4),
          // Full name (use first name from name field)
          Text(widget.user?['name']?.toString() ?? firstName,
              style: const TextStyle(color: Colors.white, fontSize: 24,
                  fontWeight: FontWeight.w800, height: 1.1)),
          const SizedBox(height: 4),
          // Designation + Plant (+ MAMR area). Wrap, not Row: an area name
          // like "Pit Side, LF #1, VAD, MS Bay" must not be clipped.
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 4,
              children: [
            if ((widget.user?['designation']?.toString() ?? '').isNotEmpty) ...[
              Icon(Icons.work_outline_rounded,
                  color: Colors.white.withOpacity(0.85), size: 12),
              const SizedBox(width: 4),
              Text(widget.user!['designation'].toString(),
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.9),
                      fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(width: 10),
            ],
            if ((widget.user?['plant']?.toString() ?? '').isNotEmpty) ...[
              Icon(Icons.factory_outlined,
                  color: Colors.white.withOpacity(0.85), size: 12),
              const SizedBox(width: 4),
              Text(widget.user!['plant'].toString() +
                      (_myMamrArea.isEmpty ? '' : ','),
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.9),
                      fontSize: 12, fontWeight: FontWeight.w600)),
            ],
            if (_myMamrArea.isNotEmpty) ...[
              const SizedBox(width: 6),
              Icon(Icons.place_rounded,
                  color: Colors.white.withOpacity(0.95), size: 13),
              const SizedBox(width: 3),
              Text('MAMR: $_myMamrArea',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12, fontWeight: FontWeight.w800)),
            ],
          ]),
          const SizedBox(height: 12),
          // ── DAILY SAFETY QUOTE — amber → orange → red sunset (SAIL theme)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.centerLeft,
                end:   Alignment.centerRight,
                colors: [
                  Color(0xFFF59E0B),   // amber-500
                  Color(0xFFEA580C),   // orange-600
                  Color(0xFFDC2626),   // red-600
                ],
                stops: [0.0, 0.55, 1.0],
              ),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: Colors.white.withOpacity(0.25), width: 1),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFDC2626).withOpacity(0.35),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(children: [
              const Icon(Icons.format_quote_rounded,
                  color: Colors.white, size: 15),
              const SizedBox(width: 6),
              Expanded(child: Text(_todaysQuote,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 11.5,
                      fontStyle: FontStyle.italic, height: 1.3,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.15,
                      shadows: [
                        Shadow(
                          color: Color(0x66000000),
                          offset: Offset(0, 1),
                          blurRadius: 2,
                        ),
                      ]))),
            ]),
          ),
          const SizedBox(height: 14),

          // Glass card — MY AI Scans + Near Miss breakdown
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SafeBackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: Colors.white.withOpacity(0.25), width: 1)),
                child: Row(children: [
                  // My AI Scans
                  Expanded(child: GestureDetector(
                    onTap: () {
                      ReportsTab.pendingStatusFilter = null;
                      ReportsTab.pendingSeverityFilter = null;
                      ReportsTab.pendingTypeFilter = 'AI_SCAN';
                      ReportsTab.pendingMyReportsOnly = true;
                      ReportsTab.pendingGoToLog = true;
                      widget.onTabChange(AppTabs.reports); // go to Reports → Log tab
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          const Icon(Icons.camera_alt_rounded,
                              color: Colors.white, size: 14),
                          const SizedBox(width: 5),
                          Text('My MAMR',
                              style: TextStyle(color: Colors.white70,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.3)),
                        ]),
                        const SizedBox(height: 4),
                        Text('$_myAiScans',
                            style: const TextStyle(color: Colors.white,
                                fontSize: 32,
                                fontWeight: FontWeight.w800, height: 1)),
                        Text('observations',
                            style: TextStyle(color: Colors.white.withOpacity(0.7),
                                fontSize: 9)),
                      ]),
                  )),
                  // Vertical divider
                  Container(width: 1, height: 60,
                      color: Colors.white.withOpacity(0.25),
                      margin: const EdgeInsets.symmetric(horizontal: 10)),
                  // My Near Miss
                  Expanded(child: GestureDetector(
                    onTap: () {
                      ReportsTab.pendingStatusFilter = null;
                      ReportsTab.pendingSeverityFilter = null;
                      ReportsTab.pendingTypeFilter = 'NEAR_MISS';
                      ReportsTab.pendingMyReportsOnly = true;
                      ReportsTab.pendingGoToLog = true;
                      widget.onTabChange(AppTabs.reports); // go to Reports → Log tab
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          const Icon(Icons.warning_amber_rounded,
                              color: Colors.white, size: 14),
                          const SizedBox(width: 5),
                          Text('My Near Miss',
                              style: TextStyle(color: Colors.white70,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.3)),
                        ]),
                        const SizedBox(height: 4),
                        Text('$_myNearMiss',
                            style: const TextStyle(color: Colors.white,
                                fontSize: 32,
                                fontWeight: FontWeight.w800, height: 1)),
                        Text('reported',
                            style: TextStyle(color: Colors.white.withOpacity(0.7),
                                fontSize: 9)),
                      ]),
                  )),
                ]),
              ))),
        ]),
      ])),
    );
  }

  Widget _glow(double size, Color color) => Container(
    width: size, height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color));

  // ═══════════════════════════════════════════════════════════════
  //  STATS GRID — 4 cards
  // ═══════════════════════════════════════════════════════════════
  Widget _statsGrid(SL sl) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(children: [
        Row(children: [
          // Total Cases → Reports (no filter)
          Expanded(child: _statTile(
              sl, I18n.t('home.totalCases'), '$_total',
              Icons.assessment_rounded, _TileTone.indigo,
              onTap: () => _goReports(null, null))),
          const SizedBox(width: 8),
          // Open → Reports filtered by the admin's FIRST status, not a literal
          // 'OPEN' that no longer exists once the stage is renamed.
          Expanded(child: _statTile(
              sl, I18n.t('home.openCases'), '$_open',
              Icons.lock_open_rounded, _TileTone.amber,
              onTap: () => _goReports(null,
                  _statuses.isEmpty ? null : _statuses.first.toUpperCase()))),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          // Critical → Reports filtered by CRITICAL severity
          Expanded(child: _statTile(
              sl, I18n.t('home.criticalCases'), '$_critical',
              Icons.warning_rounded, _TileTone.red,
              onTap: () => _goReports('CRITICAL', null))),
          const SizedBox(width: 8),
          // Closed → Reports filtered by the admin's closing status.
          Expanded(child: _statTile(
              sl, I18n.t('home.closedCases'), '$_closed',
              Icons.check_circle_rounded, _TileTone.green,
              onTap: () => _goReports(null,
                  _closedStatus.isEmpty ? null : _closedStatus))),
        ]),
      ]),
    );
  }

  /// Navigate to Reports tab with given filters applied
  void _goReports(String? severityFilter, String? statusFilter) {
    ReportsTab.pendingSeverityFilter = severityFilter;
    ReportsTab.pendingStatusFilter   = statusFilter;
    widget.onTabChange(AppTabs.reports);
  }

  /// ★ 2026-10-16 (user: "put some colors in these cards"): each tile is a
  /// solid two-stop gradient in its own colour with white text, instead of a
  /// near-white glass card with a coloured hairline. The tones are the 700/800
  /// steps, not the 500 fills used elsewhere, because white text has to clear
  /// 4.5:1 on BOTH stops (lowest: amber-700 #B45309 at 5.0:1) and the tile
  /// looks the same in light and dark mode.
  Widget _statTile(SL sl, String label, String value, IconData icon,
      _TileTone tone, {VoidCallback? onTap}) {
    final tile = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [tone.from, tone.to]),
        borderRadius: BorderRadius.circular(14),
        boxShadow: [BoxShadow(
          color: tone.to.withOpacity(sl.isDark ? 0.35 : 0.22),
          blurRadius: 12, offset: const Offset(0, 4))]),
      child: Stack(children: [
        // Large faint icon in the corner: texture, not information.
        Positioned(right: -6, bottom: -10,
          child: Icon(icon, size: 64, color: Colors.white.withOpacity(0.10))),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 32, height: 32,
              decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: Colors.white, size: 18)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.18),
                borderRadius: BorderRadius.circular(4)),
              child: Text(I18n.t('home.thisWeek'),
                  style: const TextStyle(color: Colors.white, fontSize: 10,
                      fontWeight: FontWeight.w700, letterSpacing: 0.3))),
          ]),
          const SizedBox(height: 12),
          Text(value,
              style: const TextStyle(color: Colors.white, fontSize: 26,
                  fontWeight: FontWeight.w800, height: 1)),
          const SizedBox(height: 3),
          Text(label,
              style: TextStyle(color: Colors.white.withOpacity(0.92),
                  fontSize: 11, fontWeight: FontWeight.w600)),
        ]),
      ]),
    );
    if (onTap == null) return tile;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: tile,
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  //  SAFETY SCORE GAUGE
  // ═══════════════════════════════════════════════════════════════
  Widget _safetyScoreCard(SL sl) {
    final score = _safetyScore;
    // The card takes its score band's colour (same tones as the tiles above),
    // with white ink on it. The band word used to be printed in raw amber on
    // a near-white card, about 2:1 — the "Good" in the screenshot.
    _TileTone tone;
    String label;
    if (score >= 80)      { tone = _TileTone.green;  label = 'Excellent'; }
    else if (score >= 60) { tone = _TileTone.amber;  label = 'Good'; }
    else if (score >= 40) { tone = _TileTone.orange; label = 'Average'; }
    else                  { tone = _TileTone.red;    label = 'Needs Attention'; }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [tone.from, tone.to]),
          borderRadius: BorderRadius.circular(16),
          boxShadow: [BoxShadow(
            color: tone.to.withOpacity(sl.isDark ? 0.35 : 0.22),
            blurRadius: 14, offset: const Offset(0, 4))]),
        child: Row(children: [
          // Circular gauge
          SizedBox(width: 90, height: 90,
            child: CustomPaint(
              painter: _GaugePainter(
                progress: score / 100,
                color: Colors.white,
                trackColor: Colors.white.withOpacity(0.25),
              ),
              child: Center(child: Column(
                mainAxisSize: MainAxisSize.min, children: [
                Text('$score',
                    style: const TextStyle(color: Colors.white, fontSize: 26,
                        fontWeight: FontWeight.w800, height: 1)),
                Text('/100',
                    style: TextStyle(color: Colors.white.withOpacity(0.85),
                        fontSize: 10)),
              ])),
            )),
          const SizedBox(width: 16),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(I18n.t('home.safetyScore'),
                style: TextStyle(color: Colors.white.withOpacity(0.9),
                    fontSize: 11, fontWeight: FontWeight.w600,
                    letterSpacing: 0.5)),
            const SizedBox(height: 4),
            Text(label,
                style: const TextStyle(color: Colors.white, fontSize: 18,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            _miniProgressRow(sl, 'Open vs Closed',
                _total == 0 ? 1 : _closed / _total,
                const Color(0xFF6EE7B7)),
            const SizedBox(height: 5),
            _miniProgressRow(sl, 'Critical Ratio',
                _total == 0 ? 0 : 1 - (_critical / _total),
                const Color(0xFFFCA5A5)),
          ])),
        ]),
      ),
    );
  }

  /// A labelled bar on the (coloured) safety-score card: white ink, a pale
  /// fill so the bar reads against the deep band colour.
  Widget _miniProgressRow(SL sl, String label, double v, Color color) {
    return Row(children: [
      Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(color: Colors.white.withOpacity(0.9),
            fontSize: 10)),
        const SizedBox(height: 2),
        Container(
          height: 6, width: double.infinity,
          decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.22),
              borderRadius: BorderRadius.circular(3)),
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: v.clamp(0, 1),
            child: Container(decoration: BoxDecoration(
                color: color, borderRadius: BorderRadius.circular(3))),
          )),
      ])),
      const SizedBox(width: 6),
      Text('${(v * 100).clamp(0, 100).round()}%',
          style: const TextStyle(color: Colors.white, fontSize: 11,
              fontWeight: FontWeight.w700)),
    ]);
  }

  // ═══════════════════════════════════════════════════════════════
  //  QUICK ACTIONS — 2x2 grid
  // ═══════════════════════════════════════════════════════════════
  Widget _quickActionsGrid(SL sl) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _sectionTitle(sl, I18n.t('home.quickActions'), Icons.flash_on_rounded),
        const SizedBox(height: 10),
        Row(children: [
          // AI Hazard Scan is available to every user (2026-12-22, round 2).
          Expanded(child: _actionCard(sl,
              icon: Icons.camera_alt_rounded,
              label: I18n.t('home.startScan'),
              color: const Color(0xFF8B5CF6),
              onTap: () => widget.onTabChange(AppTabs.aiScan))),
          const SizedBox(width: 8),
          Expanded(child: _actionCard(sl,
              icon: Icons.warning_amber_rounded,
              label: I18n.t('home.reportNearMiss'),
              color: const Color(0xFFF59E0B),
              onTap: () => widget.onTabChange(AppTabs.nearMiss))),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _actionCard(sl,
              icon: Icons.assessment_rounded,
              label: I18n.t('home.viewReports'),
              color: const Color(0xFF06B6D4),
              onTap: () => widget.onTabChange(AppTabs.reports))),
          const SizedBox(width: 8),
          Expanded(child: _actionCard(sl,
              icon: Icons.support_agent_rounded,
              label: I18n.t('home.askExpert'),
              color: const Color(0xFF10B981),
              onTap: () => widget.onTabChange(AppTabs.askAi))),
        ]),
        // Hidden unless the SOP Scan tab is released, or this user is an admin —
        // the same test HomeScreen._canSeeSopScan applies to the nav bar.
        //
        // Both halves are needed. HomeScreen._changeTab now refuses a hidden tab,
        // so leaving this card visible would give a normal user a quick action
        // that does nothing at all when tapped, which reads as a broken app
        // rather than an unreleased feature. The spacer is inside the condition
        // too, otherwise hiding the card leaves an 8px gap below the grid.
        const SizedBox(height: 8),
        // Fifth and sixth actions. The SOP Scan half is conditional; Ask a
        // Document is not, so this Row is full-width with one card for a normal
        // user and a pair for an admin. That shape is why the spacer above is
        // now unconditional — it used to live inside the SOP condition to avoid
        // a hanging 8px gap, which no longer applies since the row always has
        // at least one card in it.
        Row(children: [
          // Hidden unless the SOP Scan tab is released, or this user is an
          // admin — the same test HomeScreen._canSeeSopScan applies to the nav
          // bar. Both halves are needed: HomeScreen._changeTab refuses a hidden
          // tab, so leaving this card visible would give a normal user a quick
          // action that does nothing when tapped, which reads as a broken app
          // rather than an unreleased feature.
          //
          // Switches to the SOP Scan tab rather than pushing the screen. It was
          // a pushed route until the tab was added, to stop one nav tap
          // discarding pages the user walked the shop floor to photograph;
          // HomeScreen now guards that with a confirm dialog instead. Pushing as
          // well would give the same flow two entry points and two live copies
          // of its State.
          if (AdminMasterData.sopScanTabVisibleSync || _isAdmin()) ...[
            Expanded(child: _actionCard(sl,
                icon: Icons.document_scanner_rounded,
                label: I18n.t('home.scanSop'),
                color: const Color(0xFF6366F1),
                onTap: () => widget.onTabChange(AppTabs.sopScan))),
            const SizedBox(width: 8),
          ],
          // PUSHED, not a seventh bottom-nav tab. The nav bar is already at six
          // tabs with 9px labels and roughly 3px of clearance around the
          // selected pill at 320px (see _bottomNav in home_screen.dart) — a
          // seventh entry would overflow it. Pushing is also the honest shape
          // here: unlike SOP Scan this screen holds no unsaved work that a stray
          // nav tap could destroy, so it needs no tab-switch guard.
          Expanded(child: _actionCard(sl,
              icon: Icons.auto_stories_rounded,
              label: I18n.t('home.askDocument'),
              color: const Color(0xFF0EA5E9),
              onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => DocQaScreen(
                        user: widget.user,
                        toggleTheme: widget.toggleTheme,
                        onSignOut: widget.onSignOut,
                        isDark: sl.isDark,
                      ),
                    ),
                  ))),
        ]),
      ]),
    );
  }

  Widget _actionCard(SL sl, {required IconData icon, required String label,
      required Color color, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: SafeBackdropFilter(
          filter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
          child: Container(
            height: 90,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft, end: Alignment.bottomRight,
                colors: [color.withOpacity(0.12), color.withOpacity(0.03)]),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: color.withOpacity(0.3), width: 1)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Container(
                width: 36, height: 36,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: color, size: 20)),
              Text(label,
                style: TextStyle(color: sl.text1, fontSize: 12,
                    fontWeight: FontWeight.w700, height: 1.2)),
            ]),
          ))),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  //  WEEKLY TREND CHART
  // ═══════════════════════════════════════════════════════════════
  Widget _weeklyTrendCard(SL sl) {
    final data = _weeklyTrend;
    final maxV = data.fold<int>(1, (m, v) => v > m ? v : m);
    final dayLabels = ['M','T','W','T','F','S','S'];
    final todayDow  = (DateTime.now().weekday - 1) % 7;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SafeBackdropFilter(
          filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: sl.card.withOpacity(0.7),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: sl.border, width: 1)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.trending_up_rounded, color: sl.accentText, size: 16),
                const SizedBox(width: 6),
                Text(I18n.t('home.weeklyTrend'),
                    style: TextStyle(color: sl.text1, fontSize: 13,
                        fontWeight: FontWeight.w700)),
                const Spacer(),
                Text('$_thisWeek ${I18n.t('home.thisWeek').toLowerCase()}',
                    style: TextStyle(color: sl.text4, fontSize: 10)),
              ]),
              const SizedBox(height: 16),
              SizedBox(height: 90, child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: List.generate(7, (i) {
                  final v = data[i];
                  final h = maxV == 0 ? 4.0 : (v / maxV) * 70 + 4;
                  final isToday = i == 6;
                  return Expanded(child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end, children: [
                      Text(v > 0 ? '$v' : '',
                          style: TextStyle(color: sl.text3, fontSize: 9,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 3),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 600),
                        height: h,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter, end: Alignment.bottomCenter,
                            colors: isToday
                              ? [AppColors.accent, AppColors.accent.withOpacity(0.4)]
                              : [AppColors.cyan.withOpacity(0.7),
                                 AppColors.cyan.withOpacity(0.2)]),
                          borderRadius: BorderRadius.circular(4))),
                      const SizedBox(height: 4),
                      Text(dayLabels[(todayDow - (6 - i) + 7) % 7],
                          style: TextStyle(
                              color: isToday ? sl.accentText : sl.text4,
                              fontSize: 9,
                              fontWeight: isToday ? FontWeight.w800 : FontWeight.w500)),
                    ]),
                  ));
                }))),
            ]),
          ))),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  //  TOP PLANTS — horizontal bar chart
  // ═══════════════════════════════════════════════════════════════
  Widget _topPlantsCard(SL sl) {
    final list = _byPlant;
    if (list.isEmpty) return const SizedBox.shrink();
    final maxV = list.first.value;
    final colors = [
      AppColors.crit, AppColors.red, AppColors.amber,
      AppColors.cyan, AppColors.green
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: SafeBackdropFilter(
          filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: sl.card.withOpacity(0.7),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: sl.border, width: 1)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.factory_outlined, color: sl.accentText, size: 16),
                const SizedBox(width: 6),
                Text(I18n.t('home.byPlant'),
                    style: TextStyle(color: sl.text1, fontSize: 13,
                        fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 14),
              ...List.generate(list.length, (i) {
                final entry = list[i];
                final pct   = entry.value / maxV;
                final color = colors[i % colors.length];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(children: [
                    SizedBox(width: 100,
                      child: Text(entry.key,
                        style: TextStyle(color: sl.text2, fontSize: 11),
                        overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 8),
                    Expanded(child: Stack(children: [
                      Container(height: 14,
                        decoration: BoxDecoration(
                          color: sl.border.withOpacity(0.4),
                          borderRadius: BorderRadius.circular(7))),
                      FractionallySizedBox(
                        widthFactor: pct,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 800),
                          height: 14,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                                colors: [color, color.withOpacity(0.6)]),
                            borderRadius: BorderRadius.circular(7))),
                      ),
                    ])),
                    const SizedBox(width: 8),
                    SizedBox(width: 20,
                      child: Text('${entry.value}',
                          textAlign: TextAlign.right,
                          style: TextStyle(color: sl.textOn(color), fontSize: 12,
                              fontWeight: FontWeight.w800))),
                  ]),
                );
              }),
            ]),
          ))),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  //  RECENT ACTIVITY
  // ═══════════════════════════════════════════════════════════════
  Widget _recentActivity(SL sl) {
    final recent = _incidents.toList()
      ..sort((a, b) =>
          (b['date']?.toString() ?? '').compareTo(a['date']?.toString() ?? ''));
    final list = recent.take(3).toList();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          _sectionTitle(sl, I18n.t('home.recentActivity'),
              Icons.history_rounded),
          const Spacer(),
          GestureDetector(
            onTap: () => widget.onTabChange(AppTabs.reports),
            child: Row(children: [
              Text(I18n.t('home.viewAll'),
                  style: TextStyle(color: sl.accentText,
                      fontSize: 11, fontWeight: FontWeight.w600)),
              Icon(Icons.chevron_right_rounded,
                  color: sl.accentText, size: 14),
            ])),
        ]),
        const SizedBox(height: 10),
        if (list.isEmpty)
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 16),
              decoration: BoxDecoration(
                color: sl.card.withOpacity(0.6),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: sl.border)),
              child: Center(child: Column(children: [
                Icon(Icons.inbox_outlined, color: sl.text4, size: 32),
                const SizedBox(height: 8),
                Text(I18n.t('home.noData'),
                    style: TextStyle(color: sl.text3, fontSize: 12)),
              ])),
            ))
        else
          ...list.map((i) => _recentItem(sl, i)),
      ]),
    );
  }

  Widget _recentItem(SL sl, Map<String, dynamic> i) {
    final sev = i['severity']?.toString().toUpperCase() ?? 'MEDIUM';
    // Blank status resolves to the admin's first stage, not a literal 'OPEN'.
    final status = _statusOf(i);
    Color sevColor;
    switch (sev) {
      case 'CRITICAL': sevColor = AppColors.crit; break;
      case 'HIGH':     sevColor = AppColors.red;  break;
      case 'MEDIUM':   sevColor = AppColors.amber; break;
      default:         sevColor = AppColors.green;
    }
    final date = (i['date']?.toString() ?? '');
    final dateStr = date.length > 10 ? date.substring(0, 10) : date;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SafeBackdropFilter(
          filter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: sl.card.withOpacity(0.6),
              borderRadius: BorderRadius.circular(12),
              border: Border(left: BorderSide(color: sevColor, width: 3),
                top: BorderSide(color: sl.border.withOpacity(0.5)),
                right: BorderSide(color: sl.border.withOpacity(0.5)),
                bottom: BorderSide(color: sl.border.withOpacity(0.5)))),
            child: Row(children: [
              Container(
                width: 36, height: 36,
                decoration: BoxDecoration(
                  color: sevColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10)),
                child: Icon(
                    sev == 'CRITICAL' ? Icons.warning_rounded
                        : sev == 'HIGH' ? Icons.error_outline_rounded
                        : Icons.info_outline_rounded,
                    color: sl.textOn(sevColor), size: 18)),
              const SizedBox(width: 10),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(i['title']?.toString() ?? 'Untitled',
                    style: TextStyle(color: sl.text1, fontSize: 12,
                        fontWeight: FontWeight.w700),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text('${i['plant'] ?? '—'} · $dateStr',
                    style: TextStyle(color: sl.text4, fontSize: 10)),
              ])),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: sevColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(4)),
                child: Text(sev,
                    style: TextStyle(color: sl.textOn(sevColor), fontSize: 8,
                        fontWeight: FontWeight.w800))),
            ]),
          ))),
    );
  }

  Widget _sectionTitle(SL sl, String title, IconData icon) => Row(children: [
    Container(width: 3, height: 14,
        decoration: BoxDecoration(
          color: AppColors.accent,
          borderRadius: BorderRadius.circular(2))),
    const SizedBox(width: 8),
    Icon(icon, color: sl.accentText, size: 14),
    const SizedBox(width: 6),
    Text(title, style: TextStyle(color: sl.text1, fontSize: 14,
        fontWeight: FontWeight.w700)),
  ]);
}

// ═══════════════════════════════════════════════════════════════════
//  CIRCULAR GAUGE PAINTER for Safety Score
// ═══════════════════════════════════════════════════════════════════
class _GaugePainter extends CustomPainter {
  final double progress; // 0..1
  final Color color;
  final Color trackColor;
  _GaugePainter({required this.progress, required this.color,
      required this.trackColor});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 6;

    final track = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, track);

    final arc = Paint()
      ..shader = SweepGradient(
        colors: [color.withOpacity(0.4), color],
      ).createShader(Rect.fromCircle(center: center, radius: radius))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      arc,
    );
  }

  @override
  bool shouldRepaint(covariant _GaugePainter old) =>
      old.progress != progress || old.color != color;
}

/// Gradient stops for the coloured Home tiles. Every stop keeps white text
/// at or above 4.5:1 (measured: indigo 6.3, amber 5.0, red 4.8, green 5.5 on
/// the lighter stop), so nothing on a tile needs a theme-dependent colour.
class _TileTone {
  final Color from, to;
  const _TileTone(this.from, this.to);
  static const indigo = _TileTone(Color(0xFF4F46E5), Color(0xFF3730A3));
  static const amber  = _TileTone(Color(0xFFB45309), Color(0xFF92400E));
  static const red    = _TileTone(Color(0xFFDC2626), Color(0xFF991B1B));
  static const green  = _TileTone(Color(0xFF047857), Color(0xFF065F46));
  static const orange = _TileTone(Color(0xFFC2410C), Color(0xFF9A3412));
}
