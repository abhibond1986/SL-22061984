import 'dart:ui';
import 'package:flutter/material.dart';
import '../main.dart' show AppColors, SL, SLLayout;
import '../widgets/content_width.dart';
import '../services/i18n.dart';
import '../widgets/universal_app_bar.dart';
import 'analytics/overview_tab.dart';
import 'analytics/incident_log_tab.dart';
import 'analytics/data_analysis_tab.dart';
import 'analytics/plant_wise_tab.dart';
import 'analytics/mamr_stats_tab.dart';
import '../services/mamr_service.dart';
import '../widgets/safe_backdrop_filter.dart';

class ReportsTab extends StatefulWidget {
  final Map<String, dynamic>? user;
  final VoidCallback toggleTheme;
  final VoidCallback onSignOut;
  final bool isDark;

  static String? pendingStatusFilter;
  static String? pendingSeverityFilter;
  static String? pendingTypeFilter;     // ★ v35: 'AI_SCAN' or 'NEAR_MISS'
  static bool pendingMyReportsOnly = false; // ★ v35: filter to current user's reports
  static bool pendingGoToLog = false;   // ★ v35: auto-switch to Log tab

  const ReportsTab({
    super.key,
    required this.user,
    required this.toggleTheme,
    required this.onSignOut,
    required this.isDark,
  });

  @override
  State<ReportsTab> createState() => _ReportsTabState();
}

class _ReportsTabState extends State<ReportsTab>
    // TickerProvider (not Single…): the controller is REPLACED when the MAMR
    // tab appears or disappears, and a Single provider asserts on the second.
    with TickerProviderStateMixin {
  late TabController _tabController;

  /// ★ 2026-12-22: the MAMR statistics tab exists only once MAMR is visible
  /// to this user (admin has uploaded their plant's list). The controller's
  /// length has to match the tab count exactly, so it is rebuilt when the
  /// flag flips while this screen is open.
  bool _showMamr = MamrService.visibleForCurrentUser.value;
  int get _tabCount => _showMamr ? 5 : 4;

  void _onMamrVisibility() {
    final v = MamrService.visibleForCurrentUser.value;
    if (!mounted || v == _showMamr) return;
    final keep = _tabController.index;
    final old = _tabController;
    setState(() {
      _showMamr = v;
      _tabController = TabController(
          length: _tabCount,
          vsync: this,
          initialIndex: keep < _tabCount ? keep : 0);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabCount, vsync: this);
    MamrService.visibleForCurrentUser.addListener(_onMamrVisibility);
    // ★ v35: Auto-switch to Log tab if pending filters from Home
    if (ReportsTab.pendingGoToLog) {
      _tabController.index = 1;
      ReportsTab.pendingGoToLog = false;
    }
    I18n.instance.addListener(_onLocale);
  }

  void _onLocale() { if (mounted) setState(() {}); }

  @override
  void dispose() {
    I18n.instance.removeListener(_onLocale);
    MamrService.visibleForCurrentUser.removeListener(_onMamrVisibility);
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            UniversalAppBar(
              title: I18n.t('reports.heading'),
              user: widget.user,
              toggleTheme: widget.toggleTheme,
              onSignOut: widget.onSignOut,
              isDark: widget.isDark,
              showExport: false,
            ),
            const SizedBox(height: 4),
            // `wide`, matching the four analytics tabs below it, so the pill bar
            // sits directly over its own content instead of four tabs each ~470px
            // wide on a desktop browser. The TabBarView itself is NOT wrapped —
            // each tab caps its own scroll view so the swipe stays full-bleed.
            ContentWidth(
              maxWidth: SLLayout.wide,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SafeBackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: sl.glassColor,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: sl.glassBorder),
                    ),
                    child: TabBar(
                      controller: _tabController,
                      labelColor: Colors.white,
                      unselectedLabelColor: sl.text3,
                      labelStyle: const TextStyle(
                          fontSize: 13.5, fontWeight: FontWeight.w700),
                      unselectedLabelStyle: const TextStyle(fontSize: 13.5),
                      indicator: BoxDecoration(
                        color: AppColors.accent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      indicatorSize: TabBarIndicatorSize.tab,
                      dividerColor: Colors.transparent,
                      // Five tabs: scroll on a narrow phone rather than
                      // squeezing every label below the type floor.
                      isScrollable: MediaQuery.of(context).size.width < 420,
                      padding: const EdgeInsets.all(3),
                      labelPadding: MediaQuery.of(context).size.width < 420
                          ? const EdgeInsets.symmetric(horizontal: 14)
                          : EdgeInsets.zero,
                      // ★ 2026-10-04. 36 px instead of the default 46 px + 8 px
                      // padding: every pixel of this fixed header was taken
                      // from the incident list below it on a laptop screen.
                      tabs: [
                        Tab(height: 36, text: I18n.t('reports.tab.overview')),
                        Tab(height: 36, text: I18n.t('reports.tab.log')),
                        Tab(height: 36, text: I18n.t('reports.tab.analysis')),
                        Tab(height: 36, text: I18n.t('reports.tab.plantWise')),
                        // MAMR statistics: recorded / complied / pending, From–To.
                        if (_showMamr) const Tab(height: 36, text: 'MAMR'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  const OverviewTab(),
                  const IncidentLogTab(),
                  const DataAnalysisTab(),
                  const PlantWiseTab(),
                  if (_showMamr) const MamrStatsTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
