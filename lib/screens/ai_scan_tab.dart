// lib/screens/ai_scan_tab.dart
// ✅ Step chips 1-5 are fully interactive
// ✅ Duplicate image detection
// ✅ Save dialog reports the real server-upload outcome
// ✅ Save success dialog
// ✅ NEW: "Review & Edit AI Findings" hint banner at top of review sheet
// ✅ Inline edit per hazard preserved

// `File` is no longer needed here: the non-web branch that wrapped the picked
// path in one moved into ScanJobs along with the rest of the call.
import 'dart:io' show Platform;
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb, Uint8List;
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import '../services/device_permissions.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import '../main.dart';
// GeminiVision and AiRunLog are no longer referenced from this screen — the
// call and its telemetry attribution both moved into ScanJobs.
import '../services/local_db.dart';
import '../services/case_workflow.dart';
import '../services/action_photo.dart';
import '../services/network_checker.dart';
import '../services/admin_master_data.dart';
import '../services/image_storage.dart';
import '../services/sync_service.dart';
import '../services/pdf_export.dart';
import '../services/geo_service.dart';
import '../services/line_of_fire.dart';
import '../services/hazard_quality.dart';
import '../utils/image_prep.dart';
import '../widgets/analysis_progress.dart';
import '../widgets/hazard_annotated_image.dart';
import '../widgets/universal_app_bar.dart';
import '../widgets/voice_text_field.dart';
import '../services/i18n.dart';
import '../services/ai_audit_service.dart';
import '../services/ai_correction_service.dart';
import '../services/error_log_service.dart';
import '../services/scan_jobs.dart';
import '../models/error_log_entry.dart';
import 'package:uuid/uuid.dart';
import '../widgets/bottom_nav_gap.dart';
import '../widgets/content_width.dart';
import '../services/branding.dart';
import '../services/mamr_service.dart';
import '../services/assignment_notifications.dart';
import '../services/assignment_inbox.dart';
import '../services/incident_assign.dart';
import '../widgets/statutory_info.dart';
import '../widgets/mamr_area_picker.dart';

class AIScanTab extends StatefulWidget {
  final Map<String, dynamic>? user;
  final VoidCallback? toggleTheme;
  final VoidCallback? onSignOut;
  final bool isDark;
  final bool showAppBar;
  const AIScanTab({
    super.key,
    this.user,
    this.toggleTheme,
    this.onSignOut,
    this.isDark = true,
    this.showAppBar = true,
  });
  @override
  State<AIScanTab> createState() => _AIScanTabState();
}

class _AIScanTabState extends State<AIScanTab> {
  XFile?     _pickedFile;
  Uint8List? _imageBytes;
  /// The exact bytes the last analysis ran on, kept so a "Re-analyse" writes its
  /// result under the same content hash. See [_analyze].
  Uint8List? _analysedBytes;

  /// ★ 2026-12-22: the photo exactly as picked (downscaled, NO GPS stamp).
  /// The watermark is drawn onto [_imageBytes] in the background, so any
  /// analysis started after it landed used to send the AI the stamped copy —
  /// on a portrait photo the stamp's text covers much of the frame.
  Uint8List? _cleanBytes;
  bool       _analyzing = false;
  Map<String, dynamic>? _result;
  // Pristine snapshot of the AI output the moment analysis finished, so we can
  // diff it against the user's edits on save and feed real mistakes back into
  // training. Deep-copied so later edits to _result don't mutate it.
  Map<String, dynamic>? _originalAiResult;
  String     _step = '';
  String?    _savedImageHash;
  int _currentStep = 0;
  String? _savedIncidentId;
  bool    _isSaved = false;
  final Map<int, TextEditingController> _mitigationControllers = {};
  final Map<int, bool> _hazardClosed = {};
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _locationController = TextEditingController();
  /// Optional free-text/dictated note about what the photo shows.
  ///
  /// A vision model cannot always tell a rooftop from a floor slab, or an
  /// oxygen cylinder from a nitrogen one, and those distinctions change the
  /// hazard entirely — work at height versus housekeeping, oxygen enrichment
  /// versus asphyxiation. This lets the observer say so in one line. Optional by
  /// design: making it mandatory would train users to type a full stop to get
  /// past it, which is worse than an empty note because it looks like content.
  final TextEditingController _contextController = TextEditingController();
  final List<GlobalKey>  _hazardRowKeys    = [];
  int? _highlightedRow;

  // ── Initial risk estimate (5×5 matrix) ─────────────────────────────────
  //
  // The officer's own likelihood and severity ratings, 1–5. **Null means "not
  // overridden"**, not "zero": the getters below fall back to the derived
  // values, so a scan shows a starting position immediately and these fields
  // stay null until someone actually moves a picker. Storing the derived number
  // here instead would make it impossible to tell an accepted default from an
  // assessed value, which is the distinction the report has to print.
  //
  // Both MUST be cleared wherever `_result` is replaced. They describe one
  // photograph, and carrying a likelihood from the previous scan into the next
  // one is the same class of bug as a stale `_highlightedRow` — see ScanJobs
  // job-identity handling in [_syncFromJob].
  int? _likelihoodOverride;
  int? _severityRatingOverride;

  // ── MAMR — My Area My Responsibility ──────────────────────────────────
  // This tab is the MAMR tab: every observation names an area of the plant's
  // area-responsibility register, and is assigned to that area's responsible
  // person on save. Kept across _reset() on purpose — an observer usually
  // records several findings in the same area one after another.
  List<String> _mamrPlants = const [];
  String _mamrPlant = '';
  MamrRegister _mamrReg = const MamrRegister(plant: '');
  String? _mamrDept;
  String? _mamrAreaId;
  List<String> _mamrMine = const []; // areas the user is responsible for
  bool _mamrLoaded = false;
  // First / last stage of the admin's status ladder — new reports start at the
  // first, "all hazards mitigated" goes to the last. Never literal OPEN/CLOSED.
  String _firstStatus = AdminMasterData.defaultStatuses.first;
  String _lastStatus = AdminMasterData.defaultStatuses.last;

  // ── Write observation (manual MAMR entry, offline) ──
  bool _manualMode = false;
  bool? _online;
  final TextEditingController _obsCtrl = TextEditingController();
  final TextEditingController _manualActionCtrl = TextEditingController();
  String? _manualSeverity;
  Uint8List? _manualPhoto;
  Uint8List? _lastManualPhoto;
  bool _manualSaving = false;

  // GPS geo-tagging
  LocationData? _capturedLocation;
  bool _capturingLocation = false;


  // ── ADMIN MASTER DATA ────────────────────────────────────────────
  // This screen previously had NO master-data awareness at all — its
  // severity dropdown and sort order were hardcoded, so admin edits never
  // reached the AI scan review sheet.
  List<String> _severities =
      List<String>.from(AdminMasterData.defaultSeverities);

  /// The admin's severity → score scale.
  ///
  /// This screen used to display the risk score the language model invented
  /// ("riskScore": 0-100 in the prompt), which meant the Scoring tab in admin —
  /// whose own help text promises "these scores are used to calculate the overall
  /// risk score of each scan" — changed nothing here at all. That was the whole
  /// of the reported bug. The score is now derived from this map, held in state
  /// and refreshed on [AdminMasterData.revision], so an admin edit shows up on
  /// the very next frame instead of after a reinstall.
  Map<String, int> _severityScores =
      Map<String, int>.from(AdminMasterData.defaultSeverityScores);

  /// Id of the [ScanJob] whose photo/GPS this State has mirrored into its own
  /// fields, and of the one whose result it has applied.
  ///
  /// Two ids rather than one because they happen at different moments: the
  /// preview is adopted the instant the job is seen (so the user gets their
  /// photo and a spinner back immediately on re-entering the tab), while the
  /// result can only be applied once the job has finished.
  String? _adoptedJobId;
  String? _appliedJobId;

  @override
  void initState() {
    super.initState();
    _loadMasterData();
    AdminMasterData.revision.addListener(_loadMasterData);
    _loadMamr();
    MamrService.revision.addListener(_loadMamr);
    MamrService.visibleForCurrentUser.addListener(_onMamrAccess);
    // Offline → open on "Write observation", which needs no network. Only for
    // MAMR users: the typed observation is an MAMR entry.
    NetworkChecker.hasInternet().then((ok) {
      if (!mounted) return;
      setState(() {
        _online = ok;
        if (!ok && _mamrOn && _result == null && !_analyzing) _manualMode = true;
      });
    }).catchError((_) {});
    MamrService.pendingArea.addListener(_adoptPendingArea);
    // The analysis is owned by ScanJobs, not by this widget — the shell
    // disposes this State on every tab change. Listening here, and syncing in
    // _onScanJobChanged, is what turns this screen into a *view* of a running
    // job rather than its owner. Called once immediately so a job started
    // before this State existed is picked up on the first frame.
    ScanJobs.revision.addListener(_onScanJobChanged);
    // Adopt whatever is in flight WITHOUT setState — initState runs inside
    // Element.mount, i.e. during a build, and markNeedsBuild there throws
    // "setState() called during build". Direct field writes are correct at this
    // point because the first build has not happened yet.
    _syncFromJob();
    // Applying a finished result does need a frame (it calls setState and can
    // raise a snackbar), so it is deferred by exactly one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onScanJobChanged();
    });
  }

  /// Copies the background job's photo, GPS and progress caption into this
  /// State's fields. Pure field assignment — no setState, so it is safe to call
  /// from `initState` as well as from inside one.
  ///
  /// Returns true if anything changed, so the listener knows whether a rebuild
  /// is warranted.
  bool _syncFromJob() {
    final job = ScanJobs.adoptable(ScanJobKind.hazardScan);
    if (job == null) {
      // The job was cleared or belongs to another screen. Never leave a spinner
      // behind — an indefinite one is indistinguishable from a hang.
      if (_analyzing) {
        _analyzing = false;
        return true;
      }
      return false;
    }

    bool changed = false;

    // ── Mirror the photo and GPS (once per job, per State lifetime) ─────────
    // This is what makes returning to the tab mid-scan show the user's own
    // photograph again instead of the empty capture prompt.
    if (_adoptedJobId != job.id) {
      _adoptedJobId = job.id;
      _pickedFile ??= job.pickedFile;
      _imageBytes = job.previewBytes;
      _analysedBytes = job.bytes;
      _cleanBytes = job.bytes; // the job keeps the un-stamped analysis bytes
      if (job.location != null) {
        _capturedLocation = job.location;
        if (job.location!.isValid && _locationController.text.isEmpty) {
          _locationController.text =
              GeoService.getDisplayAddress(job.location!);
        }
      }
      if (_currentStep < 2) _currentStep = 2;
      changed = true;
    }

    if (job.isRunning && (!_analyzing || _step != job.step)) {
      _analyzing = true;
      _step = job.step;
      changed = true;
    }
    return changed;
  }

  /// Brings this screen into line with whatever the background analysis is
  /// doing. Safe to call at any time, including for a job this State never
  /// started.
  void _onScanJobChanged() {
    if (!mounted) return;
    if (_syncFromJob()) setState(() {});

    final job = ScanJobs.adoptable(ScanJobKind.hazardScan);
    if (job == null || job.isRunning) return;

    // ── Finished: apply once per State lifetime ────────────────────────────
    if (_appliedJobId == job.id) {
      if (_analyzing) setState(() => _analyzing = false);
      return;
    }
    _appliedJobId = job.id;
    _applyJobOutcome(job);
  }

  /// Folds a finished [ScanJob] into this screen's state.
  ///
  /// This is the code that used to sit inline after the `await` in `_analyze`.
  /// It is a separate method now for one reason: it must be callable when the
  /// analysis finished while this widget did not exist.
  void _applyJobOutcome(ScanJob job) {
    if (!mounted) return;

    // Re-adopt the report the re-analysis was asked to double-check.
    //
    // `_result` is null in a `State` that a tab switch rebuilt, so a user who
    // tapped Re-analyse and then stepped away had nothing left on screen for
    // the guard below to protect — the very failure the guard exists to
    // prevent, in the one situation this change makes ordinary. The job carries
    // the earlier report for exactly this, so put it back before deciding
    // anything.
    if (_result == null && job.previousResult != null) {
      // Both copies are deep, and separately so. The review sheet mutates
      // `_result` in place, so handing it the job's own map would write the
      // user's edits back into `previousResult` — and the next restore would
      // then take the already-edited map as the pristine baseline, silently
      // erasing every correction from the AI-accuracy diff written on save.
      _result = jsonDecode(jsonEncode(job.previousResult)) as Map<String, dynamic>;
      _originalAiResult =
          jsonDecode(jsonEncode(job.previousResult)) as Map<String, dynamic>;
      _buildHazardKeys(((_result!['hazards'] as List?) ?? const []).length);
      // The restored report is a different photograph's from anything this
      // freshly-rebuilt State might hold, and the ratings are not carried in
      // `previousResult` — so derive them again rather than keep a stale pick.
      _likelihoodOverride = null;
      _severityRatingOverride = null;
    }

    // Whether what is ALREADY on screen is a real analysis, as opposed to an
    // offline placeholder. The "don't destroy the report you were asked to
    // double-check" guard below keys on this rather than on `_result != null`:
    // an empty offline map is not a report worth protecting, and treating it as
    // one meant a retry could never replace it.
    final bool haveRealReport =
        _result != null && _result!['_isOnline'] == true;

    if (job.isFailed) {
      _logAnalysisError(
          job.error ?? job.errorMessage ?? 'unknown',
          job.stackTrace ?? StackTrace.current,
          job.errorIsNetwork);
      setState(() {
        _analyzing = false;
        _currentStep = (job.forceRefresh && haveRealReport) ? 3 : 1;
      });
      // Say the report was kept, or "Analysis failed" reads as though the user
      // just lost it. The app-wide banner carries the retry offer, so this
      // snack no longer has to be the only chance to see the failure.
      final kept = job.forceRefresh && haveRealReport
          ? ' Showing the earlier report.'
          : '';
      _snack('⚠️ ${job.errorMessage ?? 'Analysis failed'}$kept', AppColors.red);
      return;
    }

    final result = job.result;
    // A FAILED RE-ANALYSIS MUST NOT DELETE THE REPORT IT WAS ASKED TO
    // DOUBLE-CHECK. analyseImageBytes never throws and never returns null on
    // failure — it returns the offline fallback, a well-formed map with no
    // hazards — so a spent quota or a dead provider chain arrives HERE, not in
    // the failure branch above. Without this guard it would overwrite a good
    // analysis with an empty one, dispose the hazard rows, and leave the user
    // on the "not analysed" empty state with Save still enabled.
    final analysed = result != null &&
        result['_imageAnalysed'] != false &&
        result['_isOnline'] == true;
    if (job.forceRefresh && !analysed && haveRealReport) {
      final reason = result?['_offline_reason']?.toString() ?? '';
      setState(() {
        _analyzing = false;
        // A full report is on screen, so the stepper has to say so. In a State
        // rebuilt by a tab switch _syncFromJob leaves it at 2, which would show
        // "analysing" progress above a finished report.
        _currentStep = 3;
      });
      _snack(
          reason.isEmpty
              ? 'Could not re-analyse just now — showing the earlier report.'
              : 'Could not re-analyse: $reason. Showing the earlier report.',
          AppColors.amber);
      return;
    }

    final hazards = (result?['hazards'] as List?) ?? [];
    _buildHazardKeys(hazards.length);
    setState(() {
      _result = result;
      // Deep copy via JSON round-trip so edits to _result never mutate the
      // pristine snapshot we diff against on save.
      _originalAiResult = result == null
          ? null
          : jsonDecode(jsonEncode(result)) as Map<String, dynamic>;
      // A row index from the PREVIOUS, possibly longer hazard list must not
      // survive into a re-analysis.
      _highlightedRow = null;
      // Same reasoning, and it matters more: a likelihood the officer set for
      // the previous photograph would otherwise sit on this one's risk estimate
      // looking assessed. Back to derived-from-this-scan.
      _likelihoodOverride = null;
      _severityRatingOverride = null;
      _analyzing = false;
      _currentStep = 3;
    });
  }

  Future<void> _loadMasterData() async {
    try {
      final sevs = await AdminMasterData.getSeverities();
      final scores = await AdminMasterData.getSeverityScores();
      final first = await AdminMasterData.firstStatus();
      final last = await AdminMasterData.lastStatus();
      if (!mounted) return;
      setState(() {
        _severities = sevs;
        _severityScores = scores;
        if (first.isNotEmpty) _firstStatus = first;
        if (last.isNotEmpty) _lastStatus = last;
      });
    } catch (_) {}
  }

  // ── MAMR selection ─────────────────────────────────────────────────────
  Future<void> _loadMamr() async {
    try {
      final user = widget.user ?? await LocalDB.getCurrentUser();
      final plants = await MamrService.fileablePlants(user);
      var plant = _mamrPlant;
      if (!plants.contains(plant)) {
        final own = await MamrService.userPlantCode(user);
        plant = plants.contains(own)
            ? own
            : (plants.isEmpty ? own : plants.first);
      }
      final reg = await MamrService.getRegister(plant);
      final label = plant.isEmpty ? '' : await MamrService.plantLabelFor(plant);
      final mine = _ownedAreas(reg, user);
      if (!mounted) return;
      _mamrPlantLabel = label;
      setState(() {
        _mamrPlants = plants;
        _mamrPlant = plant;
        _mamrReg = reg;
        _mamrMine = mine;
        _mamrLoaded = true;
        // The reporter's own area is the most likely place, so start there.
        if (_mamrAreaId == null && mine.isNotEmpty && !_isSaved) {
          final a = reg.byId(mine.first);
          if (a != null) {
            _mamrAreaId = a.id;
            _mamrDept = a.dept;
          }
        }
        // Drop a selection the SED has since deactivated.
        final a = _mamrAreaId == null ? null : reg.byId(_mamrAreaId!);
        if (a == null || !a.active) _mamrAreaId = null;
        if (_mamrDept != null && reg.areasIn(_mamrDept!).isEmpty) {
          _mamrDept = null;
        }
      });
      _adoptPendingArea();
    } catch (_) {
      if (mounted) setState(() => _mamrLoaded = true);
    }
  }

  List<String> _ownedAreas(MamrRegister reg, Map<String, dynamic>? user) {
    final ids = AssignmentInbox.identities(user);
    final mobile = user?['mobile']?.toString() ?? '';
    return [
      for (final a in reg.activeAreas)
        if (MamrObs.ownsArea(a, ids, mobile)) a.id,
    ];
  }

  /// Home card → "Report" for one area: preselect it here.
  Future<void> _adoptPendingArea() async {
    final v = MamrService.pendingArea.value;
    if (v.isEmpty || !v.contains('|') || _isSaved) return;
    final code = v.split('|').first;
    final id = v.split('|').last;
    MamrService.pendingArea.value = '';
    final reg = code == _mamrPlant ? _mamrReg : await MamrService.getRegister(code);
    final a = reg.byId(id);
    if (a == null || !mounted) return;
    if (code != _mamrPlant) {
      _mamrPlantLabel = await MamrService.plantLabelFor(code);
      if (!mounted) return;
    }
    setState(() {
      if (!_mamrPlants.contains(code)) _mamrPlants = [..._mamrPlants, code];
      _mamrPlant = code;
      _mamrReg = reg;
      _mamrDept = a.dept;
      _mamrAreaId = a.id;
    });
  }

  Future<void> _onMamrPlant(String code) async {
    final reg = await MamrService.getRegister(code);
    _mamrPlantLabel = await MamrService.plantLabelFor(code);
    final mine = _ownedAreas(reg, widget.user ?? await LocalDB.getCurrentUser());
    if (!mounted) return;
    setState(() {
      _mamrMine = mine;
      _mamrPlant = code;
      _mamrReg = reg;
      _mamrDept = null;
      _mamrAreaId = null;
    });
  }

  /// ★ 2026-12-22 (round 2): the AI Hazard Scan is for EVERY user; the MAMR
  /// section of this tab (area picker, area requirement on save, "Write
  /// observation", MAMR titles) only for users with MAMR access — admin, SED,
  /// or an explicit grant (MamrVisibility).
  bool get _mamrOn => MamrService.visibleForCurrentUser.value;

  void _onMamrAccess() {
    if (!mounted) return;
    setState(() {
      if (!_mamrOn) {
        _manualMode = false;
        _mamrAreaId = null;
        _mamrDept = null;
      }
    });
  }

  /// The selected area — always null for a user without MAMR access, so an
  /// area chosen before access was withdrawn can never be filed.
  MamrArea? get _mamrArea => !_mamrOn || _mamrAreaId == null
      ? null
      : _mamrReg.byId(_mamrAreaId!);

  /// Display label of the register's plant ("ASP — Alloy Steels Plant"), set
  /// by [_loadMamr]. The incident's `plant` uses it so a report filed by an
  /// admin or contractor for ASP lands in ASP, not in the filer's own plant.
  String _mamrPlantLabel = '';

  Widget _mamrPicker({bool compact = false}) => !_mamrOn
      ? const SizedBox.shrink()
      : MamrAreaPicker(
        plants: _mamrPlants,
        plant: _mamrPlant,
        register: _mamrReg,
        dept: _mamrDept,
        areaId: _mamrAreaId,
        myAreaIds: _mamrMine,
        loaded: _mamrLoaded,
        locked: _isSaved,
        compact: compact,
        onPlant: _onMamrPlant,
        onDept: (d) => setState(() {
          _mamrDept = d;
          final areas = d == null ? const <MamrArea>[] : _mamrReg.areasIn(d);
          // A department with a single area needs no second tap.
          _mamrAreaId = areas.length == 1 ? areas.first.id : null;
        }),
        onArea: (id) => setState(() => _mamrAreaId = id),
      );

  /// Risk score for the report on screen, out of 100.
  ///
  /// Computed, not stored, so it tracks both the admin scale AND any severity the
  /// user corrected in the review sheet — editing a hazard from HIGH down to LOW
  /// previously left the headline score untouched, which made the correction look
  /// as though it had been ignored.
  ///
  /// The rule is [AdminMasterData.combinedScore]: the worst finding sets the
  /// base, each further hazard adds a few points, and the top-up is capped so it
  /// cannot cross the next severity level.
  ///
  /// The model's own number survives only as a last resort, for a report with no
  /// hazards and no overall risk label to score.
  int get _riskScore {
    final r = _result;
    if (r == null) return 0;
    final labels = <String>[];
    for (final h in (r['hazards'] as List?) ?? const []) {
      if (h is Map) {
        final s = h['severity']?.toString() ?? '';
        if (s.isNotEmpty) labels.add(s);
      }
    }
    final overall = r['overallRisk']?.toString() ?? '';
    if (labels.isEmpty && overall.isNotEmpty) labels.add(overall);
    if (labels.isEmpty) {
      final raw = r['riskScore'];
      return AdminMasterData.scoreForDisplay(_overallRisk, raw);
    }
    // Banded against the label the card actually shows, but flagged as already
    // being on the live scale: combinedScore reads _severityScores, so its total
    // cannot be a stale-scale artefact. That flag is what stops an honest 24
    // under a MEDIUM banner being inflated to the band floor of 35 — the banner
    // may legitimately sit above the rows, since _overallRisk keeps the model's
    // scene-level judgement and never lowers it. Only the downward cap still
    // applies here.
    return AdminMasterData.scoreForDisplay(
        _overallRisk, AdminMasterData.combinedScore(_severityScores, labels),
        onCurrentScale: true);
  }

  /// The headline risk label, reconciled with the hazard rows underneath it.
  ///
  /// The model reports "overallRisk" as a separate judgement from the individual
  /// severities, and it does not always add up: one report carried a HIGH banner
  /// above a CRITICAL hazard row. A reader who trusts the banner then files the
  /// worst finding in the report one level too low.
  ///
  /// So the banner is raised to the worst severity actually listed. It is never
  /// lowered — if the model saw the scene as a whole as worse than any single
  /// row, that judgement is kept. Severity is ranked through the admin scale, so
  /// a renamed or re-weighted level still orders correctly.
  String get _overallRisk {
    final r = _result;
    // ★ NO RESULT IS NOT A MEDIUM RESULT — 2026-09-21.
    //
    // Both exits below returned 'MEDIUM', which invented a severity band for a
    // report that never carried one, and the invented band then propagated: it
    // is stored as the incident's `severity`, it drives `_riskScore` through
    // scoreForDisplay, and it becomes the S axis of the L×S matrix. A scan whose
    // AI failed would therefore file as a mid-risk finding.
    //
    // 'UNKNOWN' is the repo's existing non-assessment label, not a new one —
    // AdminMasterData._kNoAssessmentLabels contains it and both scoreFromMap and
    // severityRating already return 0 for it, so an unrated scan renders as "—"
    // / NOT RATED instead of as a reassuring middle number.
    if (r == null) return 'UNKNOWN';
    var label = r['overallRisk']?.toString().trim() ?? '';
    var best = label.isEmpty
        ? -1
        : AdminMasterData.scoreFromMap(_severityScores, label);
    for (final h in (r['hazards'] as List?) ?? const []) {
      if (h is! Map) continue;
      final s = h['severity']?.toString().trim() ?? '';
      if (s.isEmpty) continue;
      final v = AdminMasterData.scoreFromMap(_severityScores, s);
      if (v > best) {
        best = v;
        label = s;
      }
    }
    return label.isEmpty ? 'UNKNOWN' : label;
  }

  // ── INITIAL RISK ESTIMATE: likelihood × severity, out of 25 ──────────────
  //
  // This is the figure the result card now headlines, because it is the one a
  // safety officer is trained to read and the one a plant risk register uses.
  // The 0–100 [_riskScore] above is unchanged and still governs the stored row,
  // plant averages and admin KPIs, which have history on that scale — see
  // `_buildIncident`, where both are written.
  //
  // Severity comes from the report ([_overallRisk], the worst hazard's level).
  // Likelihood cannot come from the report: nothing in a photograph shows how
  // often anyone is exposed. It is ESTIMATED from the model's confidence by
  // [AdminMasterData.likelihoodFromConfidence] — read the warning on that
  // method — and the picker stays editable so the officer can replace a proxy
  // with a judgement. `_matrixIsEstimate` is what the card uses to say which of
  // the two it is currently showing.

  int get _derivedLikelihood =>
      AdminMasterData.likelihoodFromConfidence(_result?['confidence'] ?? 0);

  int get _derivedSeverityRating =>
      AdminMasterData.severityRating(_severityScores, _overallRisk);

  int get _matrixLikelihood => _likelihoodOverride ?? _derivedLikelihood;

  int get _matrixSeverityRating =>
      _severityRatingOverride ?? _derivedSeverityRating;

  /// 1–25, or **0 when either axis is unrated** — rendered as "—", never as a
  /// low score. A scan with no confidence figure and no hand-picked likelihood
  /// has not been rated by anyone, and printing 0/25 beside the word LOW would
  /// be the unanalysed-photo-shows-MEDIUM bug in a new scale.
  int get _matrixScore =>
      AdminMasterData.matrixScore(_matrixLikelihood, _matrixSeverityRating);

  /// The band of [_matrixScore] itself, so the chip and the number cannot
  /// disagree. Deliberately NOT [_overallRisk]: that is the worst hazard's
  /// severity, a different statement, and it keeps its own place on the card.
  String get _matrixBand => AdminMasterData.matrixBandFor(_matrixScore);

  /// True while the likelihood is still the confidence-derived proxy.
  bool get _matrixIsEstimate => _likelihoodOverride == null;

  @override
  void dispose() {
    AdminMasterData.revision.removeListener(_loadMasterData);
    MamrService.revision.removeListener(_loadMamr);
    MamrService.visibleForCurrentUser.removeListener(_onMamrAccess);
    MamrService.pendingArea.removeListener(_adoptPendingArea);
    // Only the listener goes. The analysis itself is deliberately NOT touched:
    // it belongs to ScanJobs and must keep running while the user is elsewhere
    // in the app. That is the whole change.
    ScanJobs.revision.removeListener(_onScanJobChanged);
    _scrollController.dispose();
    _obsCtrl.dispose();
    _manualActionCtrl.dispose();
    _locationController.dispose();
    _contextController.dispose();
    for (final c in _mitigationControllers.values) { c.dispose(); }
    super.dispose();
  }

  String _computeHash(Uint8List bytes) {
    int h = 0;
    final step = bytes.length > 1000 ? bytes.length ~/ 500 : 1;
    for (int i = 0; i < bytes.length; i += step) {
      h ^= (bytes[i] << (i % 24));
      h  =  h & 0xFFFFFFFF;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  void _buildHazardKeys(int count) {
    _hazardRowKeys.clear();
    _mitigationControllers.forEach((_, c) => c.dispose());
    _mitigationControllers.clear();
    _hazardClosed.clear();
    for (int i = 0; i < count; i++) {
      _hazardRowKeys.add(GlobalKey());
      _mitigationControllers[i] = TextEditingController();
      _hazardClosed[i] = false;
    }
  }

  void _onBboxTap(int index) {
    setState(() => _highlightedRow =
        index == _highlightedRow ? null : index);
    if (index >= _hazardRowKeys.length) return;
    final ctx = _hazardRowKeys[index].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeInOut, alignment: 0.1);
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    // Refuse before the camera opens, not after.
    //
    // GeminiVision holds a process-wide `_isAnalyzing` mutex with a 30-second
    // wait loop, and a second concurrent call that loses that race degrades to
    // the offline fallback — a well-formed report with NO hazards, logged as
    // `reasonConcurrent`. In a safety app that is the one output we must never
    // manufacture: it would hand the user a clean bill of health for a photo
    // nothing ever looked at. So one analysis at a time, and checked here so
    // nobody is made to take a photograph we are about to turn down.
    if (ScanJobs.isRunning) {
      _snack(ScanJobs.busyMessage(), AppColors.amber);
      return;
    }
    // ✅ Step 1: Open camera/gallery IMMEDIATELY — no GPS blocking.
    // For GALLERY, pick at FULL quality (no resize) so the image's EXIF —
    // including embedded GPS — is preserved; image_picker's imageQuality/
    // maxWidth/maxHeight re-encode the file and strip all metadata.
    // We downscale in-app afterwards for fast analysis. Camera photos have
    // no useful EXIF GPS here (we watermark with live device GPS instead),
    // so we let the picker resize those directly.
    // ★ 2026-10-30: respect the user's camera choice (My Profile).
    if (source == ImageSource.camera &&
        !await DevicePermissions.guard(context, DeviceFeature.camera)) {
      return;
    }
    final picker = ImagePicker();
    final bool isGallery = source == ImageSource.gallery;
    final picked = isGallery
        ? await picker.pickImage(source: source)
        : await picker.pickImage(
            source: source, imageQuality: 80,
            maxWidth: 1024, maxHeight: 1024);
    if (picked == null) return;

    // Step 2: Read image bytes. Keep the ORIGINAL (with EXIF) for gallery so
    // GPS can be extracted; use a downscaled+compressed copy for fast analysis.
    // Both camera and gallery images are compressed for a quicker upload.
    final Uint8List originalBytes = await picked.readAsBytes();
    Uint8List bytes = _downscaleForAnalysis(originalBytes);

    // Step 3: Update state immediately — start AI analysis
    setState(() {
      _pickedFile     = picked;
      _imageBytes     = bytes;
      _cleanBytes     = bytes;
      // A new photo invalidates the previous run's byte snapshot, or a
      // re-analyse could be sent the OLD image. Same for the analysis snapshot.
      _analysedBytes  = null;
      _originalAiResult = null;
      _capturedLocation = null;
      _analyzing      = true;
      _result         = null;
      _isSaved        = false;
      _savedIncidentId = null;
      _hazardRowKeys.clear();
      _highlightedRow = null;
      // A likelihood or severity the officer picked belongs to the PREVIOUS
      // photograph. Carried over it would not merely be stale, it would be
      // stale AND presented as assessed: `_matrixIsEstimate` is false whenever
      // an override exists, so photo B's report would drop the "(est.)"
      // qualifier and print photo A's judgement as this scan's own.
      _likelihoodOverride = null;
      _severityRatingOverride = null;
      _currentStep    = 2;
      // A new photo means anything the previous job produced is history.
      _appliedJobId   = null;
      _adoptedJobId   = null;
    });

    // Step 4: Start the analysis, THEN start the GPS capture.
    //
    // This order matters. GPS runs for up to 10 seconds and cannot be
    // cancelled, so its continuation can resume long after the photo it belongs
    // to has been replaced — and every write it makes has to be addressed to
    // *that* photo's job, not to "whatever is current". `_analyze` is fully
    // synchronous and returns the job id, so capturing it here and passing it
    // down is what pins each GPS write to the right analysis. Reading the
    // `_adoptedJobId` field instead was the bug: a finished scan (a cache hit,
    // or a fast failure) followed by a new photo re-pointed that field, and
    // photo A's image and coordinates were then stamped onto photo B's job —
    // displayed, saved and exported against B's hazard analysis.
    final String? jobId = _analyze();

    // ★ Try EXIF GPS from the ORIGINAL (metadata-preserving) bytes for
    //   gallery uploads; watermark the downscaled display image.
    _captureLocationSmart(originalBytes, bytes, source, jobId);
  }

  /// True while [jobId] is still the analysis this screen is showing.
  ///
  /// Guards the *local* counterparts of the [ScanJobs] writes, which the
  /// service cannot protect. Null on both sides is a match: it means no job was
  /// ever started for this photo (the start was refused), and the photo on
  /// screen is still the one the caller was working on.
  bool _stillShowing(String? jobId) => _adoptedJobId == jobId;

  /// Captures GPS location silently in background without showing any UI.
  /// [exifBytes] retains EXIF (used for GPS extraction); [displayBytes] is the
  /// downscaled image shown/analyzed and watermarked.
  /// ★ Try EXIF GPS for gallery, device GPS for camera.
  /// [jobId] is the analysis this photo belongs to; see [_stillShowing].
  Future<void> _captureLocationSmart(Uint8List exifBytes,
      Uint8List displayBytes, ImageSource source, String? jobId) async {
    // ★ 2026-10-04: EXIF GPS is tried for EVERY photo, not only gallery picks.
    // On the web build (safetylens.in) a "camera" capture is a file from the
    // phone's own camera app, and it often carries GPS in EXIF. Where the
    // picture has a location, that is where the hazard IS — better than where
    // the device is now. Device GPS remains the fallback.
    {
      try {
        final exifLocation = await GeoService.getLocationFromExif(exifBytes).timeout(
          const Duration(seconds: 5), onTimeout: () => null);
        // Recorded on the job BEFORE the mounted gate. GPS capture used to be
        // orphaned by a tab switch for exactly the same reason the analysis was
        // — every write was behind `if (mounted)` — so a user who navigated
        // away came back to an un-watermarked photo and an empty location field
        // even though the fix had completed. The job outlives the widget, so
        // the value survives and _onScanJobChanged replays it.
        //
        // Keyed to [jobId] — the id captured when THIS photo's analysis
        // started, not the current value of the field. See the note in
        // _pickImage: reading the field let a late GPS result be addressed to
        // whatever photo had replaced this one.
        if (exifLocation != null && exifLocation.isValid) {
          ScanJobs.updateLocation(jobId, exifLocation);
          if (mounted && _stillShowing(jobId)) {
            setState(() {
              _capturedLocation = exifLocation;
              _locationController.text = GeoService.getDisplayAddress(exifLocation);
            });
          }
          // Watermark the DISPLAY image with the EXIF-derived location.
          final watermarked = await GeoService.addWatermarkToImage(displayBytes, exifLocation);
          if (watermarked != null) {
            ScanJobs.updatePreview(jobId, watermarked);
            if (mounted && _stillShowing(jobId)) {
              setState(() => _imageBytes = watermarked);
            }
          }
          return; // EXIF worked
        }
      } catch (_) {}
    }
    // Fallback to device GPS — watermark the display image.
    _captureGpsInBackground(displayBytes, jobId);
  }

  Future<void> _captureGpsInBackground(
      Uint8List originalBytes, String? jobId) async {
    LocationData? location;
    try {
      location = await GeoService.getCurrentLocation().timeout(
        const Duration(seconds: 10),
        onTimeout: () => LocationData(error: 'GPS timeout'),
      );
    } catch (e) {
      location = LocationData(error: 'GPS unavailable');
    }

    // On the job first, for the reason given in _captureLocationSmart: a tab
    // switch must not lose a location that was successfully captured.
    ScanJobs.updateLocation(jobId, location);

    // Update state silently with location data
    if (mounted && _stillShowing(jobId)) {
      setState(() {
        _capturedLocation = location;
        if (location?.isValid == true) {
          _locationController.text = GeoService.getDisplayAddress(location!);
        }
      });
    }

    // Add watermark silently if GPS was captured successfully
    if (location != null && location.isValid) {
      final watermarked = await GeoService.addWatermarkToImage(originalBytes, location);
      if (watermarked != null) {
        ScanJobs.updatePreview(jobId, watermarked);
        if (mounted && _stillShowing(jobId)) {
          setState(() {
            _imageBytes = watermarked;
          });
        }
      }
    }
  }

  /// Downscale a full-resolution gallery image (kept full so EXIF survives the
  /// pick) to ~1024px on the long edge for fast upload/analysis. Falls back to
  /// the original bytes if decoding fails.
  /// Downscale for FASTER analysis: a smaller JPEG uploads quicker and the
  /// vision model processes it faster, with negligible impact on hazard
  /// detection at 900px. Re-encode even already-small images to compress them.
  /// Delegates to [ImagePrep.downscale] — the implementation moved to
  /// lib/utils/image_prep.dart so the SOP scanner shares it instead of holding a
  /// divergent copy. Behaviour is unchanged: 900px long edge, JPEG quality 72,
  /// original returned if the re-encode is not smaller.
  Uint8List _downscaleForAnalysis(Uint8List original,
          {int maxEdge = ImagePrep.hazardMaxEdge}) =>
      ImagePrep.downscale(original, maxEdge: maxEdge, quality: 72);

  /// Runs the AI on the current photo.
  ///
  /// [forceRefresh] is set only by the explicit "Re-analyse" action, and skips
  /// the stored-analysis cache for that one call.
  ///
  /// It reuses [_analysedBytes] rather than [_imageBytes] — which matters ON WEB
  /// ONLY, this being the branch that hashes the in-memory bytes. The GPS
  /// watermark is applied to [_imageBytes] in the background AFTER the first
  /// analysis starts, so by the time the user taps re-analyse the bytes on screen
  /// can hash differently from the ones that produced the cached entry, and the
  /// fresh answer would be filed under a new key while the rejected one stayed
  /// live under the old. The mobile branch re-reads the picked file from disk on
  /// every run and is therefore stable by construction.
  /// Hands the photo to [ScanJobs] and returns immediately.
  ///
  /// **This method no longer awaits the model, and that is the point.** It used
  /// to `await GeminiVision` directly, which meant the analysis was owned by
  /// this `State` — and the shell disposes this `State` on every tab change
  /// (`home_screen.dart` swaps tabs through an `AnimatedSwitcher`, not an
  /// `IndexedStack`). The request itself kept running, since nothing in the
  /// vision chain is cancellable, but every line after the await was gated on
  /// `if (mounted)`, so a user who stepped over to Near Miss mid-scan came back
  /// to a blank "not analysed" screen: the answer had arrived, been logged, been
  /// cached, and been dropped on the floor without a word. The natural response
  /// is to photograph the same hazard again.
  ///
  /// Everything after the await now lives in [_applyJobOutcome], reached through
  /// [_onScanJobChanged], which fires whether or not this widget was alive when
  /// the answer landed.
  ///
  /// [forceRefresh] is set only by the explicit "Re-analyse" action, and skips
  /// the stored-analysis cache for that one call.
  ///
  /// It reuses [_analysedBytes] rather than [_imageBytes] — which matters ON WEB
  /// ONLY, this being the branch that hashes the in-memory bytes. The GPS
  /// watermark is applied to [_imageBytes] in the background AFTER the first
  /// analysis starts, so by the time the user taps re-analyse the bytes on screen
  /// can hash differently from the ones that produced the cached entry, and the
  /// fresh answer would be filed under a new key while the rejected one stayed
  /// live under the old. The mobile branch re-reads the picked file from disk on
  /// every run and is therefore stable by construction.
  /// Returns the id of the job that was started, or null if none was — callers
  /// pass it to the background GPS capture so its late writes stay addressed to
  /// this photo. Synchronous throughout, so the id is available to the caller
  /// before any of that work can resume.
  String? _analyze({bool forceRefresh = false}) {
    final Uint8List? bytes = forceRefresh
        ? (_analysedBytes ?? _cleanBytes ?? _imageBytes)
        : (_cleanBytes ?? _imageBytes);
    if (bytes == null) return null;
    _analysedBytes = bytes;

    // Telemetry (admin AI performance dashboard) is recorded INSIDE
    // GeminiVision, at every exit point, so failures that quietly return the
    // offline checklist are still counted. All we do here is tell it which
    // kind of run this is and who ran it.
    final tPlant = widget.user?['plant']?.toString() ?? '';
    final tDept = widget.user?['department']?.toString() ?? '';

    // The observer's optional note about the scene. Read fresh at start time,
    // not captured when the photo was taken, so a note typed or dictated
    // before capture and any correction made before "Re-analyse" are both
    // picked up. Empty is the normal case and costs nothing — the prompt block
    // disappears entirely rather than saying "no context supplied", which
    // would invite the model to comment on the absence.
    final sceneNote = _contextController.text;

    final job = ScanJobs.start(
      kind: ScanJobKind.hazardScan,
      bytes: bytes,
      filePath: _pickedFile?.path,
      pickedFile: _pickedFile,
      plant: tPlant,
      dept: tDept,
      sceneContext: sceneNote,
      forceRefresh: forceRefresh,
      // The photo to SHOW, which is not the photo we sent: by re-analyse time
      // _imageBytes carries the GPS watermark and `bytes` deliberately does not
      // (see above). Passed in at construction because ScanJobs.start notifies
      // before it returns, so this screen mirrors the job synchronously — a
      // later assignment would arrive after the watermarked image had already
      // been replaced on screen by the raw analysis bytes, and the watermarked
      // one is what gets saved and exported.
      previewBytes: _imageBytes,
      location: _capturedLocation,
      // What a failed re-analysis must not be allowed to destroy. The guard for
      // that used to read this widget's own _result, which is null in the fresh
      // State a tab switch creates — so the protection evaporated in precisely
      // the situation this whole change makes routine.
      previousResult: forceRefresh ? _result : null,
    );
    if (job == null) {
      // Something else is already in the chain's mutex. Do not leave a spinner
      // running for work that was never started.
      setState(() => _analyzing = false);
      _snack(ScanJobs.busyMessage(), AppColors.amber);
      return null;
    }
    _adoptedJobId = job.id;
    _appliedJobId = null;
    final step = forceRefresh ? 'Re-analysing hazards…' : 'Analyzing hazards…';
    // On the job, so the caption survives a tab switch too.
    ScanJobs.updateStep(job.id, step);
    setState(() {
      _analyzing = true;
      _step = step;
    });
    return job.id;
  }

  /// Asks before re-running the AI, but only when there is something to lose.
  ///
  /// A re-analysis replaces `_result` wholesale and disposes every hazard row, so
  /// any corrections the user typed into the review sheet — hazard wording,
  /// regulation, corrective action, the summary — go with it. On an untouched
  /// report there is nothing to warn about, and a confirm dialog would just be
  /// friction in front of the thing they asked for.
  Future<void> _confirmReanalyse() async {
    bool edited = false;
    try {
      edited = _originalAiResult != null &&
          jsonEncode(_result) != jsonEncode(_originalAiResult);
    } catch (_) {
      // A map that won't round-trip is not a reason to block the re-run; assume
      // unedited rather than trapping the user behind a dialog they can't clear.
      edited = false;
    }
    if (edited) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: Theme.of(ctx).colorScheme.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14)),
          title: const Text('Discard your edits?'),
          content: const Text(
              'Re-analysing asks the AI to look at this photo again from '
              'scratch. The changes you made to this report will be replaced by '
              'the new result.',
              style: TextStyle(fontSize: 13, height: 1.4)),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep my report')),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Re-analyse')),
          ],
        ),
      );
      if (ok != true) return;
    }
    // Re-checked against the SERVICE as well as local state: the dialog was
    // open across an await, and a retry fired from the app-wide failure banner
    // in the meantime would already hold the chain's mutex.
    if (!mounted || _analyzing || _isSaved || ScanJobs.isRunning) return;
    _analyze(forceRefresh: true);
  }

  /// Log AI analysis errors to admin panel for tracking
  Future<void> _logAnalysisError(
      dynamic error, StackTrace stackTrace, bool isNetworkError) async {
    try {
      await ErrorLogService.logError(ErrorLogEntry(
        id: const Uuid().v4(),
        timestamp: DateTime.now(),
        errorType: isNetworkError
            ? ErrorType.NETWORK_ERROR
            : ErrorType.AI_ANALYSIS_FAILED,
        errorMessage: error.toString(),
        stackTrace: stackTrace.toString(),
        userId: widget.user?['pno']?.toString()
            ?? widget.user?['username']?.toString() ?? 'unknown',
        userName: widget.user?['name']?.toString() ?? 'Unknown User',
        plant: widget.user?['plant']?.toString() ?? 'Unknown',
        department: widget.user?['department']?.toString(),
        apiEndpoint: 'GeminiVision', // Could be dynamic based on provider
        appVersion: '1.0.98', // Should come from app config
        platform: kIsWeb ? 'Web' : (Platform.isAndroid ? 'Android' : 'iOS'),
      ));
    } catch (e) {
      // Error logging failed - don't break the app
      print('Failed to log error: $e');
    }
  }

  // ─── STEP 3: REVIEW (with inline edit per hazard) ───────────
  void _openReviewSheet() {
    if (_result == null) return;
    // The review sheet's own "Save with edits" / "Save as-is" buttons call
    // _save() directly, so closing the sheet is what keeps those two paths shut.
    if (!_imageWasAnalysed) { _notAnalysedSnack(); return; }
    setState(() => _currentStep = 3);

    final sl        = SL.of(context);
    final riskColor = _sevColor(
        _overallRisk);
    // The matrix band's own colour, for the one chip that prints a 1-25 figure.
    // Grey when unrated, so "NOT RATED" is never dressed in a severity colour.
    final matrixChipColor =
        _matrixScore == 0 ? sl.text3 : _sevColor(_matrixBand);

    final List<Map<String, dynamic>> editableHazards =
        ((_result!['hazards'] as List?) ?? [])
            .map((h) => Map<String, dynamic>.from(h as Map))
            .toList();

    final Map<int, Map<String, TextEditingController>> editControllers = {};
    final Map<int, bool> editingIndex = {};
    // Per-row message for a reviewer-added hazard that has nothing in it yet.
    final Map<int, String> rowError = {};
    // Nothing reaches `_result` until one of the two Save buttons is pressed,
    // so the close button really does discard. Delete used to write straight
    // into `_result` and a later add would then have leaked through the same
    // list object even when the sheet was closed.
    bool deletedAny = false;

    final summaryCtrl = TextEditingController(
        text: _result!['summary']?.toString() ?? '');
    bool editingSummary = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Map<String, TextEditingController> ctrlsFor(int i) {
            if (!editControllers.containsKey(i)) {
              final h = editableHazards[i];
              editControllers[i] = {
                'name':             TextEditingController(text: h['name']?.toString() ?? ''),
                'description':      TextEditingController(text: h['description']?.toString() ?? ''),
                'regulation':       TextEditingController(text: h['regulation']?.toString() ?? ''),
                'correctiveAction': TextEditingController(text: h['correctiveAction']?.toString() ?? ''),
                'wsaCause':         TextEditingController(text: h['wsaCause']?.toString() ?? ''),
                'type':             TextEditingController(text: h['type']?.toString() ?? ''),
              };
            }
            return editControllers[i]!;
          }

          void applyEdits(int i) {
            final ctrls = ctrlsFor(i);
            editableHazards[i]['name']             = ctrls['name']!.text.trim();
            editableHazards[i]['description']      = ctrls['description']!.text.trim();
            editableHazards[i]['regulation']       = ctrls['regulation']!.text.trim();
            editableHazards[i]['correctiveAction'] = ctrls['correctiveAction']!.text.trim();
            editableHazards[i]['wsaCause']         = ctrls['wsaCause']!.text.trim();
            editableHazards[i]['type']             = ctrls['type']!.text.trim();
          }

          // ── Reviewer-added hazards ("the AI missed one") ──────────────
          //
          // Only ONE thing is required: say what the hazard is, in the name OR
          // the description. Every other column — severity, regulation, action,
          // WSA cause, type — may be left blank. A blank severity stays blank
          // (shown as NOT RATED) rather than being defaulted, because a
          // defaulted MEDIUM would be a rating nobody made, and it would feed
          // the headline band and the L×S matrix.
          bool isUserRow(int i) => editableHazards[i]['userAdded'] == true;

          bool rowIsEmpty(int i) =>
              _str(editableHazards[i]['name']).isEmpty &&
              _str(editableHazards[i]['description']).isEmpty;

          // The AI-correction log and the PDF title both key on `name`, so a
          // row described only in the description gets a short name from it.
          void fillNameFromDescription(int i) {
            if (_str(editableHazards[i]['name']).isNotEmpty) return;
            final d = _str(editableHazards[i]['description']);
            if (d.isEmpty) return;
            final firstSentence = d.split(RegExp(r'[.\n]')).first.trim();
            final base = firstSentence.isEmpty ? d : firstSentence;
            editableHazards[i]['name'] =
                base.length > 60 ? '${base.substring(0, 57).trim()}…' : base;
          }

          void addMissingHazard() {
            editableHazards.add(<String, dynamic>{
              'name': '',
              'description': '',
              'severity': '',
              'regulation': '',
              'correctiveAction': '',
              'wsaCause': '',
              'type': '',
              'userAdded': true,
              'source': 'REVIEWER',
              // No box on the photo for it; the PDF says "not marked on photo".
              'locationUnpinned': true,
            });
            final i = editableHazards.length - 1;
            ctrlsFor(i);
            editingIndex[i] = true;
          }

          /// Closes the editor on row [i]. Returns false (and keeps it open) only
          /// for a reviewer-added row that is still completely empty.
          bool finishRow(int i) {
            applyEdits(i);
            if (isUserRow(i) && rowIsEmpty(i)) {
              rowError[i] = 'Enter a hazard name or a description — '
                  'everything else is optional.';
              return false;
            }
            rowError.remove(i);
            if (isUserRow(i)) fillNameFromDescription(i);
            editingIndex[i] = false;
            return true;
          }

          void deleteRow(int i) {
            editableHazards.removeAt(i);
            deletedAny = true;
            // Re-key everything after i. The maps are keyed by list position,
            // so without this the rows below a deleted one picked up its
            // neighbour's open editor and typed-in text.
            Map<int, V> shift<V>(Map<int, V> m) => {
                  for (final e in m.entries)
                    if (e.key < i) e.key: e.value
                    else if (e.key > i) e.key - 1: e.value,
                };
            editControllers[i]?.values.forEach((c) => c.dispose());
            final c2 = shift(editControllers);
            final e2 = shift(editingIndex);
            final r2 = shift(rowError);
            editControllers..clear()..addAll(c2);
            editingIndex..clear()..addAll(e2);
            rowError..clear()..addAll(r2);
          }

          // "Save as-is" means "the AI's list, untouched". Once the reviewer has
          // added a hazard that is no longer true, so only "Save with edits" is
          // offered — otherwise a tap on the wrong button silently drops it.
          final hasUserRows =
              editableHazards.any((h) => h['userAdded'] == true);

          final fieldBg = sl.isDark
              ? const Color(0xFF1C1F2E)
              : const Color(0xFFF0F1F5);

          // ✅ NEW: Prominent hint banner — first thing user sees in review
          final hintBanner = Container(
            margin: const EdgeInsets.fromLTRB(0, 0, 0, 12),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  AppColors.accent.withOpacity(0.12),
                  AppColors.cyan.withOpacity(0.08),
                ]),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: AppColors.accent.withOpacity(0.4), width: 1)),
            child: Row(children: [
              Container(
                width: 32, height: 32,
                decoration: BoxDecoration(
                  color: AppColors.accent.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8)),
                child: const Icon(Icons.edit_note_rounded,
                    color: AppColors.accent, size: 20)),
              const SizedBox(width: 10),
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Review & Edit AI Findings',
                      style: TextStyle(color: sl.text1, fontSize: 12.5,
                          fontWeight: FontWeight.w800)),
                  const SizedBox(height: 2),
                  Text(
                      'Tap ✏️ Edit on any hazard to modify name, '
                      'severity, description, regulation, or '
                      'corrective action. Missed something? Use '
                      '"Add a missing hazard" below. Then tap Save with edits.',
                      style: TextStyle(color: sl.text3, fontSize: 10,
                          height: 1.35)),
                ])),
            ]));

          Widget editField(TextEditingController c,
              {String hint = '', int lines = 1}) =>
            TextField(
              controller: c,
              maxLines: lines,
              style: TextStyle(color: sl.text1,
                  fontSize: 11, height: 1.4),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(color: sl.text4, fontSize: 10),
                filled: true, fillColor: fieldBg,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8, vertical: 6),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(7),
                  borderSide: BorderSide(
                      color: sl.border.withOpacity(0.5))),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(7),
                  borderSide: const BorderSide(
                      color: AppColors.accent, width: 2))));

          Widget editableRow(String label, TextEditingController c,
              {int lines = 1}) =>
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                SizedBox(width: 84, child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(label, style: TextStyle(
                      color: sl.text4, fontSize: 9,
                      fontWeight: FontWeight.w600)))),
                Expanded(child: editField(c,
                    hint: label, lines: lines)),
              ]));

          return DraggableScrollableSheet(
            initialChildSize: 0.88,
            maxChildSize: 0.97,
            minChildSize: 0.5,
            builder: (_, ctrl) => Container(
              decoration: BoxDecoration(
                color: sl.isDark
                    ? const Color(0xFF1C1F2E) : Colors.white,
                borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(20))),
              child: Column(children: [
                Center(child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 4),
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                    color: sl.border,
                    borderRadius: BorderRadius.circular(99)))),

                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                  child: Row(children: [
                    // ★ EVERY SCORE IS PAIRED WITH ITS OWN BAND, in its own
                    // colour. This chip used to read '$_overallRisk · N/25' in
                    // the SEVERITY colour, which put "MEDIUM · 12/25" in cyan
                    // directly above a card reading "12/25 … HIGH" in red — the
                    // same number carrying two different band words on one
                    // screen. That is the "RISK: CRITICAL above 23 / 100"
                    // failure this scale was introduced to end, so the rule is
                    // absolute: a 1-25 figure may only ever appear beside
                    // `_matrixBand`, never beside `_overallRisk`.
                    // Two chips, not one line, because they are two different
                    // claims: the worst hazard's severity, and the matrix
                    // rating. Each keeps its own colour.
                    //
                    // Wrap inside Expanded, not three fixed Row children. Adding
                    // the second chip pushed this row to ~345pt of unshrinkable
                    // width against the 328pt available on a 360dp phone
                    // (chip + chip + "Tap Edit" + a 48pt tap target), and an
                    // Expanded can shrink to zero but cannot absorb the
                    // remainder — so at CRITICAL it was a RenderFlex overflow.
                    // The result card solved the same problem the same way.
                    Expanded(child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: riskColor.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: riskColor)),
                        child: Text(_overallRisk,
                          style: TextStyle(color: riskColor,
                              fontSize: 12,
                              fontWeight: FontWeight.w800))),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: matrixChipColor.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: matrixChipColor)),
                        child: Text(
                          _matrixScore == 0
                              ? 'NOT RATED'
                              : '$_matrixBand · $_matrixScore/25',
                          style: TextStyle(color: matrixChipColor,
                              fontSize: 12,
                              fontWeight: FontWeight.w800))),
                      Text(
                        '${editableHazards.length} Hazards Identified',
                        style: TextStyle(color: sl.text1,
                            fontSize: 14,
                            fontWeight: FontWeight.w700)),
                    ])),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.accent.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                            color: AppColors.accent.withOpacity(0.3))),
                      child: const Text('✏️ Tap Edit',
                        style: TextStyle(
                            color: AppColors.accent,
                            fontSize: 9,
                            fontWeight: FontWeight.w700))),
                    const SizedBox(width: 8),
                    IconButton(
                      padding: EdgeInsets.zero,
                      // 48x48 hit area (SLSpace.tapTarget) with a 20px glyph. An
                      // IconButton with a bare BoxConstraints() collapses to the icon
                      // size, which is below every platform's minimum target.
                      constraints: const BoxConstraints(
                          minWidth: SLSpace.tapTarget, minHeight: SLSpace.tapTarget),
                      icon: Icon(Icons.close, color: sl.text4, size: 20),
                      onPressed: () {
                        for (final m in editControllers.values) {
                          for (final c in m.values) { c.dispose(); }
                        }
                        summaryCtrl.dispose();
                        Navigator.pop(ctx);
                      }),
                  ])),
                Divider(height: 1, color: sl.border),

                Expanded(child: ListView(
                  controller: ctrl,
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 120),
                  children: [
                    // ✅ NEW: hint banner is the first item
                    hintBanner,

                    // ── GPS Location Card ──────────────────
                    if (_capturedLocation != null && _capturedLocation!.isValid)
                      _locationCard(sl),

                    // ── Editable summary ──────────────────
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: sl.isDark
                            ? const Color(0xFF252840)
                            : const Color(0xFFF5F6FA),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: sl.border.withOpacity(0.5))),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                        Row(children: [
                          Text('SUMMARY', style: TextStyle(
                              color: sl.text4, fontSize: 9,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.6)),
                          const Spacer(),
                          GestureDetector(
                            onTap: () => setLocal(() =>
                                editingSummary = !editingSummary),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: editingSummary
                                    ? AppColors.accent
                                    : AppColors.accent.withOpacity(0.1),
                                borderRadius:
                                    BorderRadius.circular(6)),
                              child: Text(
                                editingSummary ? 'Done' : 'Edit',
                                style: TextStyle(
                                  color: editingSummary
                                      ? Colors.white
                                      : AppColors.accent,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700)))),
                        ]),
                        const SizedBox(height: 6),
                        editingSummary
                          ? editField(summaryCtrl,
                              hint: 'Overall summary…', lines: 3)
                          : Text(summaryCtrl.text.isNotEmpty
                                ? summaryCtrl.text
                                : _result!['summary']?.toString() ?? '',
                              style: TextStyle(
                                  color: sl.text2,
                                  fontSize: 11, height: 1.5)),
                      ])),
                    const SizedBox(height: 10),

                    // ── Hazard cards ──────────────────────
                    ...editableHazards.asMap().entries.map((e) {
                      final i  = e.key;
                      final h  = e.value;
                      final sevLabel = _str(h['severity']);
                      final userRow = isUserRow(i);
                      // An unrated row is grey, never a severity colour.
                      final sc = sevLabel.isEmpty
                          ? sl.text3
                          : _sevColor(sevLabel);
                      final isEditing = editingIndex[i] ?? false;
                      final ctrls = isEditing ? ctrlsFor(i) : null;

                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: sl.isDark
                                ? const Color(0xFF252840)
                                : Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isEditing
                                  ? AppColors.accent.withOpacity(0.5)
                                  : sc.withOpacity(0.35),
                              width: isEditing ? 1.5 : 1)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                            Row(children: [
                              Container(
                                width: 22, height: 22,
                                decoration: BoxDecoration(
                                    color: sc, shape: BoxShape.circle),
                                child: Center(child: Text('${i+1}',
                                  style: const TextStyle(
                                    color: Colors.white, fontSize: 9,
                                    fontWeight: FontWeight.w800)))),
                              const SizedBox(width: 8),
                              Expanded(child: isEditing
                                ? editField(ctrls!['name']!,
                                    hint: userRow
                                        ? 'Hazard name (or fill Description)'
                                        : 'Hazard name')
                                : Text(_str(h['name']).isEmpty
                                        ? '—' : _str(h['name']),
                                    style: TextStyle(
                                        color: sl.text1, fontSize: 13,
                                        fontWeight: FontWeight.w700))),
                              const SizedBox(width: 8),
                              isEditing
                                ? _severityDropdown(
                                    // An AI row keeps its old fallback; a
                                    // reviewer row may stay "Not set".
                                    userRow
                                        ? sevLabel
                                        : (sevLabel.isEmpty ? 'MEDIUM' : sevLabel),
                                    sl,
                                    (val) => setLocal(() =>
                                        editableHazards[i]['severity'] = val),
                                    allowUnset: userRow)
                                : Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: sc.withOpacity(0.12),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: sc)),
                                    child: Text(
                                      sevLabel.isEmpty ? 'NOT RATED' : sevLabel,
                                      style: TextStyle(
                                          color: sc, fontSize: 10,           // Improved: was 8px
                                          fontWeight: FontWeight.w900,        // Extra bold compensates for small size
                                          letterSpacing: 0.3))),
                              const SizedBox(width: 8),
                              GestureDetector(
                                onTap: () => setLocal(() {
                                  if (isEditing) {
                                    finishRow(i);
                                  } else {
                                    ctrlsFor(i);
                                    editingIndex[i] = true;
                                  }
                                }),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: isEditing
                                        ? AppColors.green
                                        : AppColors.accent.withOpacity(0.1),
                                    borderRadius:
                                        BorderRadius.circular(7)),
                                  child: Text(
                                    isEditing ? '✓ Done' : '✏️ Edit',
                                    style: TextStyle(
                                      color: isEditing
                                          ? Colors.white
                                          : AppColors.accent,
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700)))),
                              const SizedBox(width: 6),
                              GestureDetector(
                                onTap: () => setLocal(() => deleteRow(i)),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: AppColors.red.withOpacity(0.1),
                                    borderRadius:
                                        BorderRadius.circular(7)),
                                  child: const Text(
                                    '🗑 Delete',
                                    style: TextStyle(
                                      color: AppColors.red,
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700)))),
                            ]),
                            const SizedBox(height: 8),

                            if (userRow)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: Row(children: [
                                  Icon(Icons.person_outline_rounded,
                                      size: 13, color: sl.text3),
                                  const SizedBox(width: 4),
                                  Expanded(child: Text(
                                    isEditing
                                        ? 'Added by you · only a name or a '
                                          'description is required'
                                        : 'Added by you (not detected by AI)',
                                    style: TextStyle(color: sl.text3,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600))),
                                ])),

                            if (!isEditing) ...[
                              Text(
                                h['description']?.toString() ?? '',
                                style: TextStyle(
                                    color: sl.text2,
                                    fontSize: 11, height: 1.4)),
                              const SizedBox(height: 5),
                              // Blank optional fields on a reviewer row are
                              // simply not shown, rather than as empty labels.
                              if (!userRow || _str(h['regulation']).isNotEmpty)
                                _reviewRow('⚖️ Regulation',
                                    h['regulation']?.toString() ?? '', sl),
                              if (!userRow ||
                                  _str(h['correctiveAction']).isNotEmpty)
                                _reviewRow('🔧 Action',
                                    h['correctiveAction']?.toString() ?? '', sl),
                              if ((h['wsaCause']?.toString() ?? '').isNotEmpty)
                                _reviewRow('📋 WSA Cause',
                                    h['wsaCause']?.toString() ?? '', sl),
                              if ((h['type']?.toString() ?? '').isNotEmpty)
                                _reviewRow('🔍 Type',
                                    h['type']?.toString() ?? '', sl),
                            ] else ...[
                              editableRow('Description',
                                  ctrls!['description']!, lines: 3),
                              editableRow('⚖️ Regulation',
                                  ctrls['regulation']!, lines: 2),
                              editableRow('🔧 Action',
                                  ctrls['correctiveAction']!, lines: 2),
                              editableRow('📋 WSA Cause',
                                  ctrls['wsaCause']!),
                              editableRow('🔍 Type', ctrls['type']!),
                              if (rowError[i] != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(rowError[i]!,
                                    style: TextStyle(color: sl.redText,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600))),
                              const SizedBox(height: 4),
                              GestureDetector(
                                onTap: () => setLocal(() {
                                  // A new row that was never filled in is
                                  // just removed; there is nothing to revert.
                                  if (userRow && rowIsEmpty(i)) {
                                    deleteRow(i);
                                    return;
                                  }
                                  editControllers[i]?.values
                                      .forEach((c) => c.dispose());
                                  editControllers.remove(i);
                                  rowError.remove(i);
                                  editingIndex[i] = false;
                                }),
                                child: Row(children: [
                                  Icon(Icons.undo_rounded,
                                      size: 12, color: sl.text4),
                                  const SizedBox(width: 4),
                                  Text('Discard changes',
                                    style: TextStyle(
                                        color: sl.text4, fontSize: 10)),
                                ])),
                            ],
                          ])));
                    }).toList(),

                    // ── Add a hazard the AI missed ────────────────
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => setLocal(addMissingHazard),
                        icon: const Icon(Icons.add_circle_outline_rounded,
                            size: 18, color: AppColors.accent),
                        label: const Text('Add a missing hazard',
                          style: TextStyle(
                              color: AppColors.accent,
                              fontSize: 13,
                              fontWeight: FontWeight.w700)),
                        style: OutlinedButton.styleFrom(
                          minimumSize:
                              const Size.fromHeight(SLSpace.tapTarget),
                          side: BorderSide(
                              color: AppColors.accent.withOpacity(0.6),
                              width: 1.2),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10))),
                      )),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Something in the photo the AI did not list? Add it '
                        'here. Only a name or a description is needed.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: sl.text4, fontSize: 11,
                            height: 1.35))),
                  ])),

                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
                  decoration: BoxDecoration(
                    color: sl.isDark
                        ? const Color(0xFF252840) : Colors.white,
                    border: Border(top: BorderSide(
                        color: sl.border.withOpacity(0.4)))),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                    if (editingIndex.values.any((v) => v))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.amber.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: AppColors.amber.withOpacity(0.35))),
                          child: const Row(children: [
                            Icon(Icons.edit_note_rounded,
                                color: AppColors.amber, size: 14),
                            SizedBox(width: 6),
                            Expanded(child: Text(
                              'Tap ✓ Done on each hazard to apply edits before saving.',
                              style: TextStyle(
                                  color: AppColors.amber,
                                  fontSize: 10, height: 1.4))),
                          ]))),
                    Row(children: [
                      Expanded(
                        flex: 2,
                        child: ElevatedButton.icon(
                          onPressed: () {
                            for (final i in editingIndex.keys) {
                              if (editingIndex[i] == true) {
                                applyEdits(i);
                              }
                            }
                            // Reviewer rows: an untouched blank card is
                            // dropped (the user opened it and changed their
                            // mind); anything with a name or a description
                            // is kept, whatever else is blank.
                            for (var i = editableHazards.length - 1; i >= 0; i--) {
                              if (!isUserRow(i)) continue;
                              if (rowIsEmpty(i)) {
                                editableHazards.removeAt(i);
                              } else {
                                fillNameFromDescription(i);
                              }
                            }
                            if (editingSummary) {
                              _result!['summary'] = summaryCtrl.text.trim();
                            }
                            _result!['hazards'] = editableHazards;
                            // Rows were added or removed: the per-row keys and
                            // mitigation controllers are positional and must
                            // match the new list, or Mitigate indexes past
                            // the end. Nothing is mitigated before a save, so
                            // a rebuild loses nothing.
                            _buildHazardKeys(editableHazards.length);
                            for (final m in editControllers.values) {
                              for (final c in m.values) { c.dispose(); }
                            }
                            summaryCtrl.dispose();
                            Navigator.pop(ctx);
                            setState(() => _currentStep = 4);
                            _save();
                          },
                          icon: const Icon(Icons.save_outlined,
                              size: 14, color: Colors.white),
                          label: const Text(
                            'Save with edits',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                fontSize: 13)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.green,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10))),
                        )),
                      if (!hasUserRows) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            // A deletion has always counted even under
                            // "as-is" (it used to be written to `_result` the
                            // moment it was tapped); keep that.
                            if (deletedAny) {
                              _result!['hazards'] = editableHazards;
                              _buildHazardKeys(editableHazards.length);
                            }
                            for (final m in editControllers.values) {
                              for (final c in m.values) { c.dispose(); }
                            }
                            summaryCtrl.dispose();
                            Navigator.pop(ctx);
                            setState(() => _currentStep = 4);
                            _save();
                          },
                          icon: const Icon(Icons.check_circle_outline,
                              size: 13, color: AppColors.accent),
                          label: const Text('Save as-is',
                            style: TextStyle(
                                color: AppColors.accent,
                                fontWeight: FontWeight.w700,
                                fontSize: 12)),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(
                                color: AppColors.accent, width: 1.5),
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10))),
                        )),
                      ],
                    ]),
                  ])),
              ])));
        }));
  }

  /// [allowUnset] adds a "Not set" entry (stored as '') — used for hazards the
  /// reviewer adds, where severity is optional and must not be defaulted.
  Widget _severityDropdown(
      String current, SL sl, ValueChanged<String> onChanged,
      {bool allowUnset = false}) {
    // Admin-configured severities (Admin ▸ Custom Lists). Was hardcoded, so
    // a severity added or renamed in the admin panel never appeared here.
    final sevs = _severities;
    final unset = allowUnset && current.trim().isEmpty;
    final col = unset ? sl.text3 : _sevColor(current);
    if (sevs.isEmpty) {
      return Text(unset ? 'Not set' : current,
          style: TextStyle(
              color: col,
              fontSize: 9,
              fontWeight: FontWeight.w800));
    }
    final String value = unset
        ? ''
        : (sevs.contains(current) ? current : sevs.first);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: col.withOpacity(0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: col)),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isDense: true,
          dropdownColor: sl.isDark ? const Color(0xFF252840) : Colors.white,
          style: TextStyle(
              color: col, fontSize: 9,
              fontWeight: FontWeight.w800),
          icon: Icon(Icons.arrow_drop_down,
              color: col, size: 14),
          items: [
            if (allowUnset)
              DropdownMenuItem(
                value: '',
                child: Text('Not set', style: TextStyle(
                    color: sl.text3, fontSize: 9,
                    fontWeight: FontWeight.w800))),
            ...sevs.map((s) => DropdownMenuItem(
              value: s,
              child: Text(s, style: TextStyle(
                  color: _sevColor(s), fontSize: 9,
                  fontWeight: FontWeight.w800)))),
          ],
          onChanged: (v) { if (v != null) onChanged(v); })));
  }

  // ── 5×5 matrix axis pickers ──────────────────────────────────────────────
  //
  // Words as well as numbers. "3" alone is meaningless to anyone not holding
  // the plant matrix, and the whole point of the estimate is that the officer
  // can sanity-check it on site.
  static const Map<int, String> _kLikelihoodWords = {
    1: 'Rare',
    2: 'Unlikely',
    3: 'Possible',
    4: 'Likely',
    5: 'Almost certain',
  };
  static const Map<int, String> _kSeverityWords = {
    1: 'Negligible',
    2: 'Minor',
    3: 'Moderate',
    4: 'Major',
    5: 'Catastrophic',
  };

  /// The 5×5 grid, with a crosshair on the cell the two pickers select.
  ///
  /// **Why a grid rather than a number in a circle.** This is the artefact the
  /// rating actually comes from — the matrix pinned to every plant safety
  /// noticeboard — so it is the one thing in this card worth being bold with. It
  /// also says something a lone figure cannot: WHERE the scan sits, and how
  /// close it is to the next band. "16, one cell from the corner" and "16, two
  /// steps up from where you'd expect" are different briefings.
  ///
  /// Severity runs up the rows and likelihood across the columns, so the worst
  /// cell is top-right, matching the printed matrices. The axes are deliberately
  /// unlabelled: a legend at a readable size would be wider than the grid, and
  /// the two pickers sit directly underneath in the same order (likelihood left,
  /// severity right). The crosshair — the selected row and column tinted, the
  /// intersection filled and ringed — is what makes it read as "you are here"
  /// without a legend.
  ///
  /// Cells carry no text, which is what allows the tinted fills: the documented
  /// trap with `withOpacity` surfaces is that they shift the contrast of any
  /// FOREGROUND on them, and there is none here. An unrated scan draws the whole
  /// grid neutral with no cell picked, rather than defaulting to a corner.
  Widget _matrixGrid({
    required int likelihood,
    required int severity,
    required SL sl,
  }) {
    const double cell = 13;
    const double gap = 2;
    final rated = likelihood >= 1 && severity >= 1;

    return Column(children: [
      for (var s = 5; s >= 1; s--) ...[
        if (s != 5) const SizedBox(height: gap),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var l = 1; l <= 5; l++) ...[
            if (l != 1) const SizedBox(width: gap),
            Builder(builder: (_) {
              final fill = _sevColor(AdminMasterData.matrixBandFor(l * s));
              final isCell = rated && l == likelihood && s == severity;
              final onCross = rated && (l == likelihood || s == severity);
              return Container(
                width: cell, height: cell,
                decoration: BoxDecoration(
                  color: !rated
                      ? sl.border.withOpacity(0.6)
                      : isCell
                          ? fill
                          : fill.withOpacity(onCross ? 0.34 : 0.13),
                  borderRadius: BorderRadius.circular(3),
                  border: isCell
                      ? Border.all(color: sl.text1, width: 1.6)
                      : null),
              );
            }),
          ],
        ]),
      ],
    ]);
  }

  /// One axis of the initial risk estimate.
  ///
  /// [value] of 0 means unrated and shows an empty picker rather than a 1 —
  /// there is no honest default for "nobody has judged this yet".
  ///
  /// [estimated] adds the "(est.)" suffix. It is the visible difference between
  /// a number the app derived and a number a person assessed, and it must stay
  /// visible: the derived likelihood comes from AI confidence, which measures
  /// whether the hazard is *there*, not whether it will *hurt someone*.
  Widget _matrixAxisPicker({
    required String label,
    required int value,
    required Map<int, String> words,
    required bool estimated,
    required SL sl,
    required ValueChanged<int> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // "(est.)" rides on the label rather than the value, so the qualifier
        // cannot be lost to an ellipsis when the word is long.
        Text(estimated && value > 0 ? '$label (est.)' : label,
          style: TextStyle(
            color: sl.text4, fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(height: 5),
        Container(
          // Filled rather than outlined: on a neutral card an inset field reads
          // as "you can change this", which is the whole point of these two.
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: sl.isDark ? const Color(0xFF1A1D2E) : sl.bg2,
            borderRadius: BorderRadius.circular(SLRadius.sm),
            border: Border.all(color: sl.border)),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: value >= 1 && value <= 5 ? value : null,
              isDense: true,
              isExpanded: true,
              hint: Text('Not set',
                style: TextStyle(color: sl.text4, fontSize: 13)),
              dropdownColor:
                  sl.isDark ? const Color(0xFF252840) : Colors.white,
              style: TextStyle(
                color: sl.text1, fontSize: 13, fontWeight: FontWeight.w700),
              icon: Icon(Icons.expand_more, color: sl.text4, size: 18),
              items: [
                for (var i = 1; i <= 5; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text('$i · ${words[i]}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: sl.text1, fontSize: 13,
                        fontWeight: FontWeight.w700))),
              ],
              onChanged: (v) { if (v != null) onChanged(v); }))),
      ]);
  }

  Widget _reviewRow(String label, String value, SL sl) =>
    Padding(padding: const EdgeInsets.only(top: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 90, child: Text(label, style: TextStyle(
            color: sl.text4, fontSize: 9, fontWeight: FontWeight.w600))),
        Expanded(child: Text(value, style: TextStyle(
            color: sl.text1, fontSize: 10, height: 1.4))),
      ]));

  /// True when the current result came from the failure path and nothing ever
  /// looked at the photograph — `GeminiVision._offlineFallback` sets
  /// `_imageAnalysed: false` and is the only writer of it.
  ///
  /// Read as `!= false`, never as `== true`: a real scan result does not carry
  /// the key at all, and `== true` would classify every genuine report as
  /// unanalysed and block the whole feature.
  bool get _imageWasAnalysed => _result?['_imageAnalysed'] != false;

  /// Why Review / Save / PDF / Share are inert on a failed scan. A greyed
  /// button with no explanation reads as a bug and invites a retry loop, so the
  /// buttons stay tappable and answer instead of doing nothing.
  void _notAnalysedSnack() {
    final reason = _result?['_offline_reason']?.toString().trim() ?? '';
    _snack(
        reason.isEmpty
            ? 'This photo was not analysed, so there is nothing to file. '
                'Tap "New" to rescan.'
            : 'Not analysed — $reason. Nothing to file; tap "New" to rescan.',
        const Color(0xFFD97706));
  }

  /// The banner above the action row on a failed scan, stating plainly that no
  /// report exists and pointing at the two things that DO work offline.
  Widget _notAnalysedBar(SL sl) => Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: AppColors.amber.withOpacity(0.07),
        border: Border.all(color: AppColors.amber.withOpacity(0.45)),
        borderRadius: BorderRadius.circular(10)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.block_outlined, size: 15, color: sl.amberText),
        const SizedBox(width: 7),
        Expanded(child: Text(
          'Cannot be filed. The AI never assessed this photo, so there is no '
          'risk rating and no hazard list to save, export or share. Rescan when '
          'you are back online, or record the observation on the Near Miss '
          'form — that works fully offline.',
          style: TextStyle(color: sl.text2, fontSize: 10.5, height: 1.4))),
      ]));

  // ─── STEP 4: SAVE ────────────────────────────────────────────
  Future<void> _save() async {
    if (_result == null) return;

    // ★ THE GUARD THAT ACTUALLY ENFORCES IT — 2026-09-21.
    //
    // The button styling above is cosmetic; this is the rule. `_save` is
    // reached from three places (the two buttons in the review sheet and the
    // Save button), and the review sheet's own buttons were never gated, so a
    // UI-only fix leaves a live path. Anything that files an incident has to
    // re-check the condition itself rather than trust that the widget that
    // called it was drawn in the right state.
    //
    // This is the boundary the register depends on: past this line the row
    // gets a severity, a risk score, an L×S matrix and a PDF, and none of
    // those mean anything for an image no model ever read.
    if (!_imageWasAnalysed) {
      _notAnalysedSnack();
      return;
    }

    // MAMR: an observation belongs to an area, and the area decides who must
    // comply. No area, no filing — same rule as the analysis guard above.
    // Only for MAMR users: everyone else files an ordinary AI hazard scan.
    if (_mamrOn && _mamrArea == null) {
      _snack(
          _mamrReg.isEmpty
              ? 'MAMR areas are not set up for ${_mamrPlant.isEmpty ? 'your plant' : _mamrPlant} — contact your SED.'
              : 'Choose the MAMR area first (top of the page).',
          const Color(0xFFD97706));
      if (_scrollController.hasClients) {
        _scrollController.animateTo(0,
            duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
      }
      return;
    }

    if (_imageBytes != null) {
      final hash = _computeHash(_imageBytes!);
      if (_savedImageHash == hash) {
        _snack('This image was already saved. Scan a new photo.',
            const Color(0xFFD97706));
        return;
      }
      final existing   = await LocalDB.getIncidents();
      final alreadySaved = existing.any(
          (inc) => inc['imageHash']?.toString() == hash);
      if (alreadySaved) {
        if (!mounted) return;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (_) => AlertDialog(
            backgroundColor: Theme.of(context).colorScheme.surface,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
            title: const Row(children: [
              Icon(Icons.warning_amber_rounded,
                  color: Color(0xFFD97706), size: 22),
              SizedBox(width: 8),
              Text('Duplicate Image',
                style: TextStyle(fontSize: 16,
                    fontWeight: FontWeight.w700)),
            ]),
            content: const Text(
              'This image was already saved as a report.\n'
              'Save again as a new entry?',
              style: TextStyle(fontSize: 13, height: 1.5)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel',
                    style: TextStyle(color: Colors.grey))),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFD97706)),
                child: const Text('Save Anyway',
                    style: TextStyle(color: Colors.white,
                        fontWeight: FontWeight.w700))),
            ]));
        if (confirm != true) return;
      }
    }

    final user  = await LocalDB.getCurrentUser() ?? {};
    final incident = _buildIncident(user);
    final dbInc    = Map<String, dynamic>.from(incident);
    dbInc['hazards'] = jsonEncode(incident['hazards']);

    if (_imageBytes != null) {
      final hash         = _computeHash(_imageBytes!);
      dbInc['imageHash'] = hash;
      _savedImageHash    = hash;

      // Persist the FULL image to file storage so it survives the
      // imageBase64 purge and is available later for the PDF (with bbox
      // overlays) and the detail view. On web there's no file system, so we
      // keep the inline base64 which the web build tolerates.
      if (!kIsWeb) {
        try {
          final ref = await ImageStorage.saveImage(
              dbInc['id']?.toString() ?? '', _imageBytes!);
          if (ref != null) dbInc['imageRef'] = ref;
        } catch (_) {}
      } else {
        dbInc['imageBase64'] = base64Encode(_imageBytes!);
      }
    }

    await LocalDB.saveIncident(dbInc);
    // ★ 2026-09-07: the result of this push is now WATCHED, not discarded.
    //
    // It used to be `SyncService.pushIncident(dbInc).catchError((_) => false);` —
    // a bare fire-and-forget whose false was thrown away — while the dialog below
    // showed a green tick reading "Synced to Google Sheets · Visible to admin"
    // unconditionally. So a report that never reached the server told the user it
    // had, and the user's own report was then invisible on their other device with
    // nothing anywhere on screen to suggest why. The push still does not block the
    // save (the worker is standing in front of the hazard); the difference is that
    // the dialog now waits on this future and says what actually happened.
    final uploadResult = SyncService.pushIncident(dbInc).catchError((e) {
      debugPrint('AiScanTab: push failed for ${dbInc['id']}: $e');
      return false;
    });
    // The downloadable PDF is built right away from the saved row (including
    // every edit and every hazard the reviewer added), and the save dialog
    // offers it as soon as it is ready.
    final pdfBytes = _pdfBytesFor(dbInc, user);
    _uploadPdfBackground(dbInc, user, prebuilt: pdfBytes);

    // ★ v35: Trigger background AI audit (silently cross-verifies with another model)
    if (_imageBytes != null && _result != null) {
      final primarySource = _result!['_source']?.toString() ?? 'unknown';
      // Build incident with parsed hazards for comparison
      final auditIncident = Map<String, dynamic>.from(dbInc);
      if (incident['hazards'] is List) {
        auditIncident['hazards'] = incident['hazards'];
      }
      AiAuditService.auditIncident(
        incident: auditIncident,
        imageBytes: _imageBytes!,
        primarySource: primarySource,
      );  // Fire-and-forget — no await
    }

    // ★ AI correction feedback loop: if the user edited the AI's output, record
    // each changed field so an admin can later decide whether the AI was wrong
    // (→ training data) or the user just preferred different wording.
    if (_originalAiResult != null && _result != null) {
      final incId = dbInc['id']?.toString() ?? '';
      AiCorrectionService.recordResultEdits(
        incidentId: incId,
        incidentType: 'AI_SCAN',
        original: _originalAiResult!,
        edited: _result!,
        imageHash: _savedImageHash ?? '',
        plant: (user['plant'] ?? '').toString(),
        editedBy: (user['name'] ?? user['username'] ?? '').toString(),
        aiSource: _result!['_source']?.toString() ?? '',
        // Pass the image so a removed hazard (false positive) can be fed to
        // training immediately without waiting for admin review.
        imageBase64: _imageBytes != null ? base64Encode(_imageBytes!) : '',
      ).catchError((_) => 0); // Fire-and-forget — never block the save.
    }

    // The report is persisted, so the background job is finished business. It
    // has to be dropped here or the app-wide failure banner keeps offering
    // "Try again" for a photo whose report is already in the database: a
    // successful retry would then replace `_result` and rebuild every hazard
    // row while `_savedIncidentId` still points at the saved incident, so the
    // mitigation sheet would close hazards that are not the ones on record.
    // _reset() is not called here — the user is meant to keep seeing what they
    // saved — so this is the only place the release can happen.
    if (ScanJobs.adoptable(ScanJobKind.hazardScan) != null) {
      ScanJobs.clear();
    }
    _adoptedJobId = null;
    _appliedJobId = null;

    setState(() {
      _isSaved         = true;
      _savedIncidentId = dbInc['id']?.toString();
      _currentStep     = 5;
    });
    // The responsible person's My Assignments card / bell on THIS device.
    AssignmentNotifications.refresh().catchError((_) {});

    if (mounted) {
      _showSaveSuccessDialog(dbInc, uploadResult, pdfBytes);
    }
  }

  void _showSaveSuccessDialog(
      Map<String, dynamic> incident, Future<bool> uploadResult,
      Future<Uint8List> pdfBytes) {
    // Settled value of [pdfBytes], read by the Download button. Kept outside
    // the builder so a tap never waits on a future it has already seen finish.
    Uint8List? readyPdf;
    // Swallow here too: the FutureBuilder shows the failure, and an error
    // future must never surface as an unhandled exception.
    pdfBytes.then((b) { if (b.isNotEmpty) readyPdf = b; }).catchError((_) {});
    final sl = SL.of(context);
    final id = incident['id']?.toString() ?? '';
    final shortId = id.length > 8 ? id.substring(id.length - 8) : id;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: sl.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 70, height: 70,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const LinearGradient(
                  begin: Alignment.topLeft, end: Alignment.bottomRight,
                  colors: [Color(0xFF10B981), Color(0xFF059669)]),
                boxShadow: [BoxShadow(
                  color: AppColors.green.withOpacity(0.3),
                  blurRadius: 16, spreadRadius: 2)]),
              child: const Icon(Icons.check_rounded,
                  color: Colors.white, size: 40)),
            const SizedBox(height: 14),
            Text('Report Saved Successfully',
                style: TextStyle(color: sl.text1, fontSize: 17,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text('Report ID: #$shortId',
                style: TextStyle(color: sl.text3, fontSize: 11,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: sl.card2,
                borderRadius: BorderRadius.circular(12)),
              child: Column(children: [
                _saveRow(Icons.save_outlined, 'Saved locally',
                    'Available offline', AppColors.green, sl),
                const SizedBox(height: 8),
                // Reports the REAL outcome of the upload. The three states are
                // deliberately distinct — and the failed state is not phrased as
                // an error, because nothing was lost: the report is safe on this
                // device and the next sync will carry it up. What the user needs
                // to know is only that it is not on their other device YET.
                FutureBuilder<bool>(
                  future: uploadResult,
                  builder: (_, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return _saveRow(Icons.cloud_sync_outlined,
                          'Uploading to server', 'Please wait…',
                          AppColors.amber, sl);
                    }
                    if (snap.data == true) {
                      return _saveRow(Icons.cloud_done_outlined,
                          'Synced to server',
                          'Visible on your other devices', AppColors.green, sl);
                    }
                    return _saveRow(Icons.cloud_off_outlined,
                        'Saved on this device only',
                        'Not uploaded yet — it will sync automatically when the '
                            'connection returns',
                        AppColors.red, sl);
                  },
                ),
                const SizedBox(height: 8),
                FutureBuilder<Uint8List>(
                  future: pdfBytes,
                  builder: (_, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return _saveRow(Icons.picture_as_pdf_outlined,
                          'Preparing PDF report', 'Please wait…',
                          AppColors.amber, sl);
                    }
                    if (snap.hasError || (snap.data?.isEmpty ?? true)) {
                      return _saveRow(Icons.picture_as_pdf_outlined,
                          'PDF not ready', 'Tap Download PDF to try again',
                          AppColors.red, sl);
                    }
                    return _saveRow(Icons.picture_as_pdf_rounded,
                        'PDF report ready',
                        'Includes your edits and added hazards',
                        AppColors.green, sl);
                  },
                ),
              ])),
            const SizedBox(height: 14),
            // ★ The downloadable PDF is the primary action after a save — it
            // is what the reporter files or forwards. It sits ABOVE the share
            // row and is enabled the moment the PDF has been built.
            FutureBuilder<Uint8List>(
              future: pdfBytes,
              builder: (_, snap) {
                final busy = snap.connectionState != ConnectionState.done;
                return SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: busy
                        ? null
                        : () async {
                            Navigator.pop(ctx);
                            final b = readyPdf ??
                                (snap.hasData && snap.data!.isNotEmpty
                                    ? snap.data : null);
                            if (b == null) {
                              // Build failed the first time: rebuild on tap.
                              await _downloadPdf(incident);
                              return;
                            }
                            try {
                              await PdfExport.downloadPdfBytes(b,
                                  fileName: PdfExport.pdfFileName(incident));
                              if (mounted && kIsWeb) {
                                _snack('PDF downloaded', AppColors.green);
                              }
                            } catch (e) {
                              if (mounted) {
                                _snack('Could not save the PDF: $e',
                                    AppColors.red);
                              }
                            }
                          },
                    icon: busy
                        ? const SizedBox(
                            width: 16, height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.download_rounded,
                            size: 18, color: Colors.white),
                    label: Text(
                        busy ? 'Preparing PDF…' : 'Download PDF report',
                        style: const TextStyle(color: Colors.white,
                            fontSize: 13, fontWeight: FontWeight.w800)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.red,
                      disabledBackgroundColor:
                          AppColors.red.withOpacity(0.55),
                      minimumSize: const Size.fromHeight(SLSpace.tapTarget),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10))),
                  ),
                );
              },
            ),
            const SizedBox(height: 10),
            // Share buttons row
            Row(children: [
              Expanded(child: _shareBtn(
                iconWidget: _whatsAppIcon(20),
                label: 'WhatsApp',
                color: const Color(0xFF25D366),
                onTap: () { Navigator.pop(ctx); _shareViaWhatsApp(incident); },
              )),
              const SizedBox(width: 8),
              Expanded(child: _shareBtn(
                icon: Icons.email_outlined,
                label: 'Email',
                color: const Color(0xFF1976D2),
                onTap: () { Navigator.pop(ctx); _shareViaEmail(incident); },
              )),
              const SizedBox(width: 8),
              Expanded(child: _shareBtn(
                icon: Icons.share_rounded,
                label: 'More',
                color: AppColors.accent,
                onTap: () { Navigator.pop(ctx); _shareGeneric(incident); },
              )),
            ]),
            const SizedBox(height: 12),
            // The reporter can hand the job to someone other than the area's
            // responsible person (or to someone at all, if nobody is linked).
            if (MamrObs.isMamr(incident)) ...[
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    final res = await IncidentAssign.pickAndSave(
                        context, incident,
                        title: 'Assign this job to');
                    if (res.message.isNotEmpty) {
                      _snack(res.message,
                          res.changed ? AppColors.accent : AppColors.red);
                    }
                  },
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
                  label: Text(
                    IncidentAssign.hasAssignee(incident)
                        ? 'Assigned to ${IncidentAssign.assigneeName(incident)}. Change'
                        : 'Assign this job to someone',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10))),
                ),
              ),
              const SizedBox(height: 8),
            ],
            Row(children: [
              Expanded(child: ElevatedButton.icon(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.check_rounded,
                    size: 14, color: Colors.white),
                label: const Text('Done',
                    style: TextStyle(color: Colors.white,
                        fontSize: 12, fontWeight: FontWeight.w700)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.green,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10))),
              )),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _saveRow(IconData icon, String title, String sub, Color color, SL sl) {
    return Row(children: [
      Container(
        width: 28, height: 28,
        decoration: BoxDecoration(
          color: color.withOpacity(0.15),
          borderRadius: BorderRadius.circular(8)),
        child: Icon(icon, color: color, size: 15)),
      const SizedBox(width: 10),
      Expanded(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: TextStyle(
            color: sl.text1, fontSize: 12,
            fontWeight: FontWeight.w700)),
        Text(sub, style: TextStyle(color: sl.text4, fontSize: 10)),
      ])),
      Icon(Icons.check_circle, color: color, size: 16),
    ]);
  }

  // ─── SHARE HELPERS ───────────────────────────────────────────
  Widget _shareBtn({IconData? icon, Widget? iconWidget, required String label,
      required Color color, required VoidCallback onTap}) {
    final sl = SL.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: color.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withOpacity(0.4))),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          iconWidget ?? Icon(icon, color: color, size: 20),
          const SizedBox(height: 4),
          Text(label, style: TextStyle(color: sl.textOn(color), fontSize: 10,
              fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }

  Widget _whatsAppIcon(double size) {
    return Container(
      width: size, height: size,
      decoration: const BoxDecoration(
        color: Color(0xFF25D366),
        shape: BoxShape.circle,
      ),
      child: Icon(Icons.phone, color: Colors.white, size: size * 0.6),
    );
  }

  // ★ 2026-10-03: every share button sends the PDF REPORT FILE.
  //
  // These used to send text: WhatsApp got a summary plus a Drive link (which
  // needed a network round-trip first and silently fell back to plain text
  // when the upload failed), Email opened a mailto: with a text body, and
  // More shared text only. All three now attach the same PDF the Export
  // button produces. On a phone WhatsApp and Email both open the system share
  // sheet with the PDF attached — Android/iOS let an app hand a FILE to another
  // app only through that sheet. On a browser that cannot share files the PDF
  // is downloaded instead, and the snack bar says so.
  Future<void> _sharePdf(Map<String, dynamic> incident,
      {String channel = 'share'}) async {
    _snack('Preparing PDF report...', AppColors.accent);
    try {
      final user = await LocalDB.getCurrentUser() ?? {};
      final title = incident['title']?.toString() ?? 'Hazard Report';
      final severity = incident['severity']?.toString() ?? '';
      final plant = incident['plant']?.toString() ?? '';
      final pdfUrl = incident['pdfUrl']?.toString() ?? '';
      final caption = '${Branding.appTitle} - Hazard Report\n'
          '$title${severity.isEmpty ? '' : ' ($severity)'}'
          '${plant.isEmpty ? '' : ' - $plant'}'
          '${pdfUrl.isEmpty ? '' : '\nOnline copy: $pdfUrl'}';
      final outcome = await PdfExport.shareIncidentPdf(
        incident:     incident,
        reporterName: user['name']?.toString() ?? Branding.defaultReporter,
        reporterPno:  user['pno']?.toString()  ?? '',
        imageBytes:   _imageFor(incident),
        text:    channel == 'whatsapp' ? '' : caption,
        subject: '${Branding.appTitle}: $title',
      );
      if (!mounted) return;
      if (outcome == 'downloaded') {
        _snack(channel == 'share'
                ? 'PDF downloaded - this browser cannot share files directly'
                : 'PDF downloaded - attach it in ${channel == 'whatsapp' ? 'WhatsApp' : 'your email'}',
            AppColors.accent);
      }
    } catch (e) {
      if (mounted) _snack('Could not create the PDF: $e', AppColors.red);
    }
  }

  Future<void> _shareViaWhatsApp(Map<String, dynamic> incident) =>
      _sharePdf(incident, channel: 'whatsapp');

  Future<void> _shareViaEmail(Map<String, dynamic> incident) =>
      _sharePdf(incident, channel: 'email');

  Future<void> _shareGeneric(Map<String, dynamic> incident) =>
      _sharePdf(incident);

  // ─── STEP 5: MITIGATE ────────────────────────────────────────
  void _openMitigateSheet() {
    if (_result == null) return;
    if (!_isSaved) {
      _snack('Save the scan first (Step 4) before mitigating',
          AppColors.amber);
      return;
    }
    setState(() => _currentStep = 5);
    final hazards = (_result!['hazards'] as List?) ?? [];
    final sl      = SL.of(context);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setLocal) => DraggableScrollableSheet(
          initialChildSize: 0.88,
          maxChildSize: 0.97,
          minChildSize: 0.5,
          builder: (_, ctrl) => Container(
            decoration: BoxDecoration(
              color: sl.isDark ? const Color(0xFF1C1F2E) : Colors.white,
              borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20))),
            child: Column(children: [
              Center(child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 4),
                width: 40, height: 4,
                decoration: BoxDecoration(
                    color: sl.border,
                    borderRadius: BorderRadius.circular(99)))),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                child: Row(children: [
                  Container(
                    width: 28, height: 28,
                    decoration: BoxDecoration(
                      color: AppColors.purple.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(8)),
                    child: const Icon(Icons.engineering_rounded,
                        color: AppColors.purple, size: 16)),
                  const SizedBox(width: 10),
                  Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                    Text('Mitigate Hazards',
                      style: TextStyle(color: sl.text1,
                          fontSize: 15,
                          fontWeight: FontWeight.w700)),
                    Text('Add corrective action per hazard & close',
                      style: TextStyle(color: sl.text4, fontSize: 10)),
                  ])),
                  IconButton(
                    padding: EdgeInsets.zero,
                    // 48x48 hit area (SLSpace.tapTarget) with a 20px glyph. An
                    // IconButton with a bare BoxConstraints() collapses to the icon
                    // size, which is below every platform's minimum target.
                    constraints: const BoxConstraints(
                        minWidth: SLSpace.tapTarget, minHeight: SLSpace.tapTarget),
                    icon: Icon(Icons.close, color: sl.text4, size: 20),
                    onPressed: () => Navigator.pop(ctx)),
                ])),
              Divider(height: 1, color: sl.border),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(children: [
                  Text(
                    '${_hazardClosed.values.where((v) => v).length}'
                    ' / ${hazards.length} closed',
                    style: TextStyle(color: sl.text4, fontSize: 11)),
                  const SizedBox(width: 10),
                  Expanded(child: ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: hazards.isEmpty ? 0
                          : _hazardClosed.values.where((v) => v).length
                              / hazards.length,
                      minHeight: 6,
                      backgroundColor: sl.border.withOpacity(0.3),
                      valueColor: const AlwaysStoppedAnimation<Color>(
                              AppColors.green)))),
                ])),
              Expanded(child: ListView.separated(
                controller: ctrl,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 100),
                itemCount: hazards.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final h      = Map<String, dynamic>.from(hazards[i] as Map);
                  final sc     = _sevColor(
                      h['severity']?.toString() ?? 'MEDIUM');
                  final closed = _hazardClosed[i] ?? false;
                  final ctrl2  = _mitigationControllers[i]!;

                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: closed
                          ? AppColors.green.withOpacity(0.05)
                          : (sl.isDark
                              ? const Color(0xFF252840) : Colors.white),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: closed
                            ? AppColors.green.withOpacity(0.5)
                            : sc.withOpacity(0.35),
                        width: closed ? 1.5 : 1)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                      Row(children: [
                        Container(
                          width: 20, height: 20,
                          decoration: BoxDecoration(
                            color: closed ? AppColors.green : sc,
                            shape: BoxShape.circle),
                          child: Center(child: closed
                            ? const Icon(Icons.check,
                                color: Colors.white, size: 11)
                            : Text('${i+1}',
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 9,
                                    fontWeight: FontWeight.w800)))),
                        const SizedBox(width: 8),
                        Expanded(child: Text(
                          h['name']?.toString() ?? '—',
                          style: TextStyle(
                            color: closed ? sl.text3 : sl.text1,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            decoration: closed
                                ? TextDecoration.lineThrough : null))),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: sc.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: sc)),
                          child: Text(
                            (h['severity']?.toString() ?? '—').substring(0,
                                  (h['severity']?.toString().length ?? 4)
                                  .clamp(0, 4)),
                            style: TextStyle(color: sc,
                                fontSize: 10, fontWeight: FontWeight.w800))),
                      ]),
                      if (!closed) ...[
                        const SizedBox(height: 6),
                        if ((h['correctiveAction']?.toString() ?? '').isNotEmpty)
                          Container(
                            padding: const EdgeInsets.all(7),
                            margin: const EdgeInsets.only(bottom: 6),
                            decoration: BoxDecoration(
                              color: AppColors.accent.withOpacity(0.06),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(
                                  color: AppColors.accent.withOpacity(0.25))),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                              const Text('🔧 ', style: TextStyle(fontSize: 10)),
                              Expanded(child: Text(
                                'AI suggests: ${h['correctiveAction']}',
                                style: const TextStyle(
                                    color: AppColors.accent,
                                    fontSize: 9, height: 1.4))),
                            ])),
                        Text('Your corrective action / comment:',
                          style: TextStyle(color: sl.text3, fontSize: 10,
                              fontWeight: FontWeight.w600)),
                        const SizedBox(height: 4),
                        TextField(
                          controller: ctrl2,
                          maxLines: 2,
                          style: TextStyle(color: sl.text1, fontSize: 12),
                          decoration: InputDecoration(
                            hintText: 'Describe what was done…',
                            hintStyle: TextStyle(color: sl.text4, fontSize: 11),
                            filled: true,
                            fillColor: sl.isDark
                                ? const Color(0xFF1C1F2E)
                                : const Color(0xFFF5F6FA),
                            contentPadding: const EdgeInsets.all(10),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: BorderSide(
                                  color: sl.border.withOpacity(0.4))),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(9),
                              borderSide: const BorderSide(
                                  color: AppColors.green, width: 2)))),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: () {
                              if (ctrl2.text.trim().isEmpty) {
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                  const SnackBar(
                                  content: Text('Add a comment first'),
                                  backgroundColor: Color(0xFFD97706)));
                                return;
                              }
                              setLocal(() {
                                _hazardClosed[i] = true;
                              });
                              setState(() {
                                _hazardClosed[i] = true;
                              });
                              _saveHazardMitigation(i, h, ctrl2.text.trim());
                            },
                            icon: const Icon(Icons.lock_rounded,
                                size: 14, color: Colors.white),
                            label: const Text('Close this hazard',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700)),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.green,
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(9))))),
                      ] else ...[
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.green.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                                color: AppColors.green.withOpacity(0.3))),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                            const Icon(Icons.check_circle_outline,
                                color: AppColors.green, size: 14),
                            const SizedBox(width: 6),
                            Expanded(child: Text(
                              ctrl2.text.isNotEmpty
                                  ? ctrl2.text : 'Hazard closed',
                              style: const TextStyle(
                                  color: AppColors.green,
                                  fontSize: 11, height: 1.4))),
                          ])),
                      ],
                    ]));
                })),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                child: Column(children: [
                  if (_hazardClosed.values.every((v) => v) && hazards.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.green.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                              color: AppColors.green.withOpacity(0.4))),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                          Icon(Icons.celebration_rounded,
                              color: AppColors.green, size: 18),
                          SizedBox(width: 8),
                          Text('All hazards mitigated!',
                            style: TextStyle(
                                color: AppColors.green,
                                fontSize: 13,
                                fontWeight: FontWeight.w700)),
                        ]))),
                  Row(children: [
                    Expanded(child: ElevatedButton.icon(
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.done_all_rounded,
                          size: 14, color: Colors.white),
                      label: const Text('Done',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 12, fontWeight: FontWeight.w700)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.purple,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10))),
                    )),
                  ]),
                ])),
            ])))));
  }

  Future<void> _saveHazardMitigation(
      int idx, Map<String, dynamic> hazard, String comment) async {
    if (_savedIncidentId == null) return;
    final all = await LocalDB.getIncidents();
    final incIdx = all.indexWhere(
        (i) => i['id']?.toString() == _savedIncidentId);
    if (incIdx < 0) return;

    dynamic rawHazards = all[incIdx]['hazards'];
    List hazards = [];
    if (rawHazards is String) {
      try { hazards = jsonDecode(rawHazards); } catch (_) {}
    } else if (rawHazards is List) {
      hazards = rawHazards;
    }

    if (idx < hazards.length) {
      final updated = Map<String, dynamic>.from(hazards[idx] as Map);
      updated['mitigationComment'] = comment;
      updated['mitigatedAt']       = DateTime.now().toIso8601String();
      updated['mitigated']         = true;
      hazards[idx] = updated;
    }

    all[incIdx]['hazards'] = jsonEncode(hazards);
    final allClosed = _hazardClosed.values.every((v) => v);
    // The admin's LAST stage, not a literal 'CLOSED' — a renamed final stage
    // would otherwise leave the row off the ladder and miscounted.
    // An MAMR observation is NOT auto-closed by the reporter: Complied is the
    // responsible person's (or SED's) call, made from the incident screen.
    if (allClosed && !MamrObs.isMamr(all[incIdx])) {
      // ★ 2026-10-16: closed on the spot by the REPORTER (the verifier under
      // CaseWorkflow), so the close is legitimate — but it used to leave the
      // case-level corrective action blank, and the PDF then showed a closed
      // case with no action. The per-hazard comments ARE the action.
      final me = await LocalDB.getCurrentUser();
      final notes = <String>[
        for (final h in hazards.whereType<Map>())
          if ((h['mitigationComment']?.toString().trim() ?? '').isNotEmpty)
            '${h['name'] ?? 'Hazard'}: ${h['mitigationComment'].toString().trim()}',
      ];
      final now = DateTime.now().toIso8601String();
      final from = all[incIdx]['status']?.toString() ?? '';
      all[incIdx]['status']   = _lastStatus;
      all[incIdx]['closedAt'] = now;
      if ((all[incIdx]['correctiveAction']?.toString().trim() ?? '').isEmpty) {
        all[incIdx]['correctiveAction'] = notes.join(' | ');
      }
      all[incIdx]['actionBy'] = CaseWorkflow.signature(me);
      all[incIdx]['actionTakenAt'] = now;
      all[incIdx]['closedBy'] = CaseWorkflow.signature(me);
      all[incIdx]['verifiedBy'] = CaseWorkflow.signature(me);
      all[incIdx]['verifiedAt'] = now;
      CaseWorkflow.log(all[incIdx], user: me, event: 'closed_on_spot',
          role: 'Reporter', from: from, to: _lastStatus,
          note: notes.join(' | '));
    }

    await LocalDB.saveIncident(all[incIdx]);
    SyncService.pushIncident(all[incIdx]).catchError((_) => false);
  }

  static String _str(Object? v) => v?.toString().trim() ?? '';

  /// The row that should title the report: highest severity among findings the
  /// app actually believes. Returns null when nothing qualifies.
  ///
  /// "Confirmed" here means the quality pipeline left no doubt-marker on the row:
  ///
  /// * `absenceUnconfirmed` — [HazardQuality.auditAbsenceClaim] judged its
  ///   "something is missing" claim unsupported by the photograph.
  /// * `unmeasuredFigure` — it quotes a distance, weight or voltage a single
  ///   photograph cannot establish.
  /// * `severityBeforeAudit` / `severityBeforeViewCap` — its severity was reduced
  ///   by an audit, so the number beside it is not what the model argued for.
  ///
  /// Rows disclaiming themselves never reach here at all: `auditUnverifiable`
  /// has already moved them to `verifyOnSite`.
  ///
  /// Ties go to the earliest row, so a genuinely tied pair still titles
  /// deterministically rather than by map iteration order.
  /// The rows `HazardQuality.auditUnverifiable` moved out of `hazards`.
  ///
  /// Read from [_result] rather than passed down, because the list is a sibling
  /// of `hazards` in the result map and every caller that needs it already has
  /// `_result` in scope. Returns const [] when absent, so callers can treat the
  /// feature as simply off on older saved reports.
  List<Map<String, dynamic>> _verifyOnSiteItems() {
    final raw = _result?[HazardQuality.kVerifyOnSiteKey];
    if (raw is! List) return const <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[
      for (final e in raw)
        if (e is Map) e.cast<String, dynamic>(),
    ];
  }

  Map<String, dynamic>? _strongestConfirmedHazard(List<dynamic> hazards) {
    Map<String, dynamic>? best;
    var bestRank = -1;
    for (final h in hazards) {
      if (h is! Map) continue;
      final row = Map<String, dynamic>.from(h);
      if (row['absenceUnconfirmed'] == true) continue;
      if (row.containsKey('unmeasuredFigure')) continue;
      if (row.containsKey('severityBeforeAudit')) continue;
      if (row.containsKey('severityBeforeViewCap')) continue;
      if (_str(row['name']).isEmpty) continue;
      final rank = HazardQuality.severityRank(_str(row['severity']));
      if (rank > bestRank) {
        bestRank = rank;
        best = row;
      }
    }
    return best;
  }

  Map<String, dynamic> _buildIncident(Map<String, dynamic> user) {
    final hazards        = (_result!['hazards'] as List?) ?? [];
    // ✅ FIX: Safe access to first hazard — guard against null/non-Map entries
    Map<String, dynamic> firstHazardMap = <String, dynamic>{};
    String firstHazard = 'AI Hazard Scan';
    // ★ TITLE COMES FROM THE STRONGEST **CONFIRMED** FINDING — 2026-09-07.
    // It used to be `hazards.first`, i.e. whatever order the model happened to
    // emit, with no regard to severity or to whether the app believed the row.
    // A live report was therefore headed "AI Hazard Scan: Suspended cabin
    // without visible secondary retention" — a LOW row that HazardQuality had
    // already flagged as an unproven absence claim — while the MEDIUM corrosion
    // finding sat second and untitled. The headline of a safety document is the
    // one line that gets read in a list, quoted in a mail and pasted into a
    // register, so it must not be the weakest sentence in the report.
    final titleRow = _strongestConfirmedHazard(hazards);
    if (titleRow != null) {
      firstHazardMap = titleRow;
      firstHazard = _str(titleRow['name']).isEmpty
          ? 'AI Hazard Scan'
          : _str(titleRow['name']);
    } else if (hazards.isNotEmpty && hazards.first is Map) {
      // Rows exist but none is confirmed. Say that, rather than asserting one of
      // them: an unproven row in the title reads as a finding to everyone
      // downstream, and no amount of hedging inside the body undoes it.
      try {
        firstHazardMap = Map<String, dynamic>.from(hazards.first as Map);
      } catch (_) {}
      firstHazard = 'observations to verify on site';
    }

    // Build base incident
    // ★ v35: Include detected section for department-wise alerts & analytics
    final detectedSection = _result!['detectedSection']?.toString() ?? 'GENERAL';
    final sectionCues = _result!['sectionCues']?.toString() ?? '';

    final incident = <String, dynamic>{
      'id':              DateTime.now().millisecondsSinceEpoch.toString(),
      // Plain hazard title; "MAMR: <area>" is set below only when an area
      // was chosen (MAMR users).
      'title':           firstHazard.toString(),
      'plant':           _mamrPlantLabel.isNotEmpty
                         ? _mamrPlantLabel
                         : (user['plant']?.toString() ?? 'SSO Ranchi'),
      // MAMR: `dept` is the AREA's department — where the hazard is — so the
      // department analytics answer "which shop has the open findings". The
      // reporter's own department is kept in `reporterDept`.
      'dept':            _mamrArea != null
                         ? _mamrArea!.dept
                         : (user['department']?.toString().isNotEmpty == true
                             ? user['department'].toString()
                             : detectedSection),
      'reporterDept':    user['department']?.toString() ?? '',
      'detectedSection': detectedSection,
      'sectionCues':     sectionCues,
      // ★ 2026-10-04: the GPS place name (from the photo's EXIF or the
      // device) when one was captured; the placeholder only when there is none.
      'location':        _locationController.text.trim().isNotEmpty
                         ? _locationController.text.trim()
                         : 'AI scan result — $detectedSection',
      'severity':        _overallRisk,
      // Was `?? 'Multiple causes'`, which is not a member of the WSA-13 master
      // list, so it landed in the admin panel's "WSA-13 Pareto — Root Causes"
      // as a stray the analytics screens had to fuzzy-match back. '' means
      // honestly unclassified, which a chart can show as such.
      //
      // NOTE: this only fixes the fallback. The hazard-level `wsaCause` above it
      // is still a free-text controller (see the editable hazard sheet), so a
      // typo or an invented model string can still reach this field. Making that
      // a dropdown constrained to the master list is the real fix and has not
      // been done — HazardValidator currently penalises an off-list value in the
      // confidence score but does not correct it.
      'wsaCategory':     firstHazardMap['wsaCause']?.toString() ?? '',
      'obsType':         'N/A',
      'summary':         _result!['summary']?.toString() ?? '',
      'desc':            _result!['summary']?.toString() ?? '',
      'immediateAction': firstHazardMap['correctiveAction']?.toString()
                         ?? 'Investigate per IS 14489:2018',
      // Still 'AI_SCAN': the MAMR tab IS the photo-scan path, and ~15 places
      // (analytics type filters, the PDF, the AI audit, the log) key on this
      // value. An MAMR observation is told apart by `mamrAreaId` — see
      // MamrObs.isMamr — so old AI-scan history and new MAMR rows share one
      // series instead of splitting it.
      'type':            'AI_SCAN',
      'status':          _firstStatus,
      'date':            DateTime.now().toIso8601String(),
      'reportedBy':      user['name']?.toString() ?? Branding.defaultReporter,
      'reportedByPno':   user['pno']?.toString()  ?? '',
      'people':          '0',
      'hazards':         hazards,
      // The admin-scaled 0–100 score. DELIBERATELY STILL WRITTEN even though
      // the screen now headlines the 1–25 matrix figure: every stored row,
      // plant average and admin KPI in the app has history on this scale, and
      // silently starting to write 12 where 30 used to go would not "switch
      // scales", it would corrupt the series — a 1–25 number is a plausible
      // 0–100 number, so nothing downstream could detect the change. Analytics
      // reads this field; the PDF and the screen read the matrix fields below.
      'riskScore':       _riskScore,
      // The initial risk estimate as shown on screen, stored as three separate
      // numbers rather than just the product. A stored "12" cannot be audited
      // or re-derived later; L and S can, and `matrixLikelihoodEstimated` is
      // what tells a reader months from now whether a person judged the
      // likelihood or the app inferred it from AI confidence.
      'matrixLikelihood': _matrixLikelihood,
      'matrixSeverity':   _matrixSeverityRating,
      'matrixScore':      _matrixScore,
      'matrixBand':       _matrixBand,
      'matrixLikelihoodEstimated': _matrixIsEstimate,
      'confidence':      _result!['confidence']   ?? 0,
      // Whether anything actually read the photograph. `_save` now refuses to
      // file a row where this is false, so in normal operation it is always
      // true — it is written anyway because _buildIncident also feeds
      // `_exportPdf` and the share text, and because a row that reaches another
      // device has no other way to tell: the screen's in-memory
      // `_imageAnalysed` is not part of the stored incident, which is how an
      // unanalysed scan used to export a full risk banner from the incident log.
      'aiAnalysed':      _imageWasAnalysed,
      // Carried into the record so the exported PDF and any later reader see the
      // same qualification the screen showed. A general-view scan that is filed
      // without it becomes, months later, an unqualified severity.
      if (_result!['_viewUninspectable'] == true) 'viewCaveat':
          _result!['viewCaveat']?.toString() ?? HazardQuality.kUninspectableCaveat,
      // Findings the model disclaimed itself. Carried alongside `hazards` rather
      // than inside it so every count, chart and KPI that reads `hazards` keeps
      // describing confirmed non-conformances only — which is the whole point of
      // moving them out. See HazardQuality.auditUnverifiable.
      if (_result![HazardQuality.kVerifyOnSiteKey] is List &&
          (_result![HazardQuality.kVerifyOnSiteKey] as List).isNotEmpty)
        HazardQuality.kVerifyOnSiteKey:
            _result![HazardQuality.kVerifyOnSiteKey],
      // The scan's line-of-fire verdict and standalone danger zones, so the
      // PDF and any other device print the same line-of-fire strip the
      // screen showed — including "checked, none" (2026-11-06).
      if (_result![LineOfFireGeometry.kCheckKey] is Map)
        LineOfFireGeometry.kCheckKey: _result![LineOfFireGeometry.kCheckKey],
      'ptw_required':    _result!['ptw_required']?.toString() ?? 'None',
      'section_specific_risks': _result!['section_specific_risks'] ?? [],
      'imageBase64':     _imageBytes != null
                         ? base64Encode(_imageBytes!) : null,
      'thumbnailBase64': _imageBytes != null
                         ? _generateThumbnail(_imageBytes!) : null,
    };

    // ── MAMR area, category and responsible person(s) ──
    final area = _mamrArea;
    if (area != null) {
      incident['mamrAreaId'] = area.id;
      incident['mamrDept'] = area.dept;
      incident['mamrArea'] = area.area;
      // No category: that step was removed 2026-10-15 (the hazard list
      // already classifies the finding). Old rows keep theirs.
      // Snapshot: a later reassignment must not rewrite who owned this one.
      incident['mamrResponsible'] = area.responsibleSnapshot();
      // Heading names the AREA (2026-10-15); the headline hazard moves to a
      // sub-line so it is not lost.
      incident['mamrFinding'] = firstHazard.toString();
      incident['title'] = 'MAMR: ${area.area}';
      // Auto-assign to the first responsible person who has an app account.
      // A co-owner (two names in one Excel cell) is matched through the
      // snapshot by AssignmentInbox, so both see it.
      final owner = area.persons.where((p) => p.isLinked).toList();
      if (owner.isNotEmpty) {
        incident['assignedTo'] = owner.first.username;
        incident['assignedToName'] = owner.first.name;
        incident['assignedAt'] = DateTime.now().toIso8601String();
      }
      if (_locationController.text.trim().isEmpty) {
        incident['location'] = '${area.dept} · ${area.area}';
      }
      // Automatic compliance deadline from the worst severity — see
      // MamrDeadlines. Editable later on the incident screen.
      incident['targetDate'] =
          MamrDeadlines.targetFor(DateTime.now(), _overallRisk);
    }

    // ✅ Add GPS location data if available
    if (_capturedLocation != null && _capturedLocation!.isValid) {
      incident['latitude'] = _capturedLocation!.latitude;
      incident['longitude'] = _capturedLocation!.longitude;
      incident['locationAccuracy'] = _capturedLocation!.accuracy;
      incident['locationAddress'] = _capturedLocation!.address;
      incident['locationTimestamp'] = _capturedLocation!.timestamp.toIso8601String();
    }

    return incident;
  }

  /// ★ Generate a tiny thumbnail (60px wide) for the incident log card
  /// Stored as base64 JPEG — typically 2-4KB (safe for localStorage)
  String? _generateThumbnail(Uint8List imageBytes) {
    try {
      final decoded = img.decodeImage(imageBytes);
      if (decoded == null) return null;
      final thumb = img.copyResize(decoded, width: 60);
      final jpgBytes = img.encodeJpg(thumb, quality: 50);
      return base64Encode(jpgBytes);
    } catch (e) {
      print('Thumbnail generation failed: $e');
      return null;
    }
  }

  /// Builds the report PDF for a just-saved [incident] ONCE. The same future
  /// feeds the Drive upload and the "Download PDF" button in the save dialog,
  /// so the file the user downloads is byte-for-byte the one on the server,
  /// and the tap is instant.
  Future<Uint8List> _pdfBytesFor(
      Map<String, dynamic> incident, Map<String, dynamic> user,
      {Uint8List? image}) =>
      PdfExport.generateIncidentReportBytes(
        incident:     incident,
        reporterName: user['name']?.toString() ?? Branding.defaultReporter,
        reporterPno:  user['pno']?.toString()  ?? '',
        imageBytes:   image ?? _imageFor(incident),
      );

  Future<void> _uploadPdfBackground(
      Map<String, dynamic> incident, Map<String, dynamic> user,
      {Uint8List? image, Future<Uint8List>? prebuilt}) async {
    try {
      print('PDF Upload: generating PDF for incident ${incident['id']}...');
      final pdfBytes = await (prebuilt ??
          _pdfBytesFor(incident, user, image: image));
      if (pdfBytes.isEmpty) {
        print('PDF Upload: FAILED — empty PDF bytes');
        return;
      }
      print('PDF Upload: generated ${pdfBytes.length} bytes, uploading to Drive...');

      // Wait to ensure: (1) incident row exists in sheet, (2) no AI call contention
      await Future.delayed(const Duration(seconds: 8));

      final url = await SyncService.uploadPdfToDrive(
        incidentId: incident['id']?.toString() ?? '',
        pdfBytes:   pdfBytes,
        fileName:   'SafetyLens_${incident['id']}.pdf',
      );
      if (url != null && url.isNotEmpty) {
        print('PDF Upload: SUCCESS — $url');
        // Record the PDF URL on the LOCAL row only.
        //
        // ★ 2026-10-03: this used to be `pushIncident({'id': .., 'pdfUrl': ..})`
        // — a two-key row. `pdfUrl` has no server column, so the upsert carried
        // nothing but the id; but if it reached Supabase before (or instead of)
        // the real save, it INSERTED a blank row with that id, and its success
        // then marked the local report synced. The full report was never
        // retried, and every other device's log showed an empty row — or, with
        // no `type`, nothing at all.
        await LocalDB.updateIncidentFields(
            incident['id']?.toString() ?? '', {'pdfUrl': url});
      } else {
        print('PDF Upload: uploadPdfToDrive returned null/empty URL');
      }
    } catch (e) {
      print('PDF Upload: EXCEPTION — $e');
    }
  }

  Future<void> _exportPdf() async {
    if (_result == null) return;
    // Same rule as _save: a PDF is the most quotable artefact the app produces,
    // and an unanalysed scan exported to paper loses every on-screen caveat.
    if (!_imageWasAnalysed) { _notAnalysedSnack(); return; }
    final user     = await LocalDB.getCurrentUser() ?? {};
    final incident = _buildIncident(user);
    try {
      _snack('Generating PDF…', AppColors.accent);
      await PdfExport.downloadOrShareIncident(
        incident:     incident,
        reporterName: user['name']?.toString() ?? Branding.defaultReporter,
        reporterPno:  user['pno']?.toString()  ?? '',
        imageBytes:   _imageBytes,
      );
      if (mounted) _snack(
          kIsWeb ? 'PDF downloaded' : 'PDF ready to share',
          AppColors.green);
    } catch (e) {
      if (mounted) _snack('PDF failed: $e', AppColors.red);
    }
  }

  void _shareReport() {
    if (_result == null) return;
    if (!_imageWasAnalysed) { _notAnalysedSnack(); return; }
    final sl = SL.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: sl.card,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40, height: 4,
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: sl.border,
                borderRadius: BorderRadius.circular(2)),
            ),
            Text('Share Report',
              style: TextStyle(color: sl.text1, fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _shareOption(
                  icon: Icons.chat_rounded,
                  color: const Color(0xFF25D366),
                  label: 'WhatsApp',
                  onTap: () { Navigator.pop(context); _shareResultWhatsApp(); },
                ),
                _shareOption(
                  icon: Icons.email_rounded,
                  color: const Color(0xFF1976D2),
                  label: 'Email',
                  onTap: () { Navigator.pop(context); _shareResultEmail(); },
                ),
                _shareOption(
                  icon: Icons.more_horiz_rounded,
                  color: sl.text3,
                  label: 'Other',
                  onTap: () { Navigator.pop(context); _shareResultGeneric(); },
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _shareOption({
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onTap,
  }) {
    final sl = SL.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Column(children: [
        Container(
          width: 56, height: 56,
          decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            shape: BoxShape.circle,
            border: Border.all(color: color.withOpacity(0.3)),
          ),
          child: Icon(icon, color: color, size: 28),
        ),
        const SizedBox(height: 8),
        Text(label, style: TextStyle(
          color: sl.textOn(color), fontSize: 12, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  // Result-sheet shares (before the report is saved): the same PDF, built
  // from the current result. See _sharePdf.
  Future<void> _shareResultPdf(String channel) async {
    // Same guard as _exportPdf: a photo the AI never analysed has no report.
    if (!_imageWasAnalysed) { _notAnalysedSnack(); return; }
    final user = await LocalDB.getCurrentUser() ?? {};
    await _sharePdf(_buildIncident(user), channel: channel);
  }

  Future<void> _shareResultWhatsApp() => _shareResultPdf('whatsapp');

  Future<void> _shareResultEmail() => _shareResultPdf('email');

  Future<void> _shareResultGeneric() => _shareResultPdf('share');

  void _reset() {
    // Release the background job as well, or the app-wide banner would keep
    // offering to retry a photo that is no longer on screen, and re-entering
    // this tab would re-adopt the report the user just cleared. A job still in
    // flight is only marked abandoned — its future cannot be cancelled and it
    // still holds the vision chain's mutex, so pretending it is gone would let
    // the next scan race into that mutex and degrade to the offline fallback.
    // Guarded by kind: clearing here must not cancel a Near Miss photo scan
    // running in the other tab.
    if (ScanJobs.adoptable(ScanJobKind.hazardScan) != null) {
      ScanJobs.clear();
    }
    _adoptedJobId = null;
    _appliedJobId = null;
    for (final c in _mitigationControllers.values) { c.dispose(); }
    _mitigationControllers.clear();
    _hazardClosed.clear();
    setState(() {
      _pickedFile      = null; _imageBytes = null;
      _analysedBytes   = null;
      _cleanBytes      = null;
      // Cleared with _result, not left dangling: a snapshot of the PREVIOUS
      // photo's analysis is what the edit-diff feedback loop would compare
      // against if anything ever read it before the next analysis lands.
      _originalAiResult = null;
      _result          = null; _analyzing  = false;
      // Same rule as _pickImage: the ratings describe one photograph and must
      // not outlive it. Clearing the report but keeping the rating would leave
      // the next scan pre-judged.
      _likelihoodOverride = null;
      _severityRatingOverride = null;
      _hazardRowKeys.clear(); _highlightedRow = null;
      _isSaved         = false; _savedIncidentId = null;
      _currentStep     = 0;
    });    _adoptPendingArea();
  }

  void _snack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg, style: const TextStyle(fontSize: 12)),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      margin: const EdgeInsets.all(12),
    ));
  }

  // ─────────────────────────────────────────────────────────────
  //  BUILD
  // ─────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    return Container(
      color: Colors.transparent,
      child: SafeArea(child: Column(children: [
        if (widget.showAppBar)
          UniversalAppBar(
            title: _mamrOn ? I18n.t('aiScan.title') : I18n.t('aiScan.titlePlain'),
            subtitle: _mamrOn
                ? I18n.t('aiScan.subtitle')
                : I18n.t('aiScan.subtitlePlain'),
            user: widget.user,
            toggleTheme: widget.toggleTheme,
            onSignOut: widget.onSignOut,
            isDark: widget.isDark,
          ),
        Expanded(child: SingleChildScrollView(
          controller: _scrollController,
          // MEASURED, not guessed: 80 was a literal that under-shot the
          // 60px bar plus a gesture inset, clipping the last result card.
          padding: EdgeInsets.fromLTRB(
              14, 14, 14, BottomNavGap.height(context) + 16),
          // Capped and centred, because this tab is used by safety officers on
          // desktop browsers as well as on phones, and uncapped it stretched a
          // phone layout across the full window — 500px-wide Likelihood and
          // Severity dropdowns, the 73px risk matrix marooned in whitespace, and
          // summary copy running past 130 characters a line. Wraps the CHILD, not
          // the scroll view, so the scroll gesture stays full-bleed. Below
          // SLLayout.content this is a no-op, so phones are unaffected.
          child: ContentWidth(
            child: _analyzing
                ? _analyzingView()
                : _result != null
                    ? _resultView(sl)
                    : _emptyView(sl),
          ),
        )),
      ])));
  }

  // ─────────────────────────────────────────────────────────────────
  //  TYPE FLOOR ON THE RESULTS PAGE
  //
  //  Everything from here to the end of the results helpers used literal font
  //  sizes between 8 and 10.5, chosen one widget at a time: the hazard table's
  //  three column headers were 9, the title above them 10, the body cells 10.5,
  //  the severity pill 8, the validation strip 9. Eleven distinct sizes inside
  //  one screen is not a hierarchy — it is noise, and the small end of it is
  //  below what a reader can take in on a phone held at arm's length in a plant.
  //
  //  The scale is now the two existing tokens and nothing else:
  //    SLText.minLabel (12) — section eyebrows, table headers, body cells
  //    SLText.minBadge (11) — pills, counts, chips, per-hazard annotations
  //  Anything tracked (letterSpacing set) is an eyebrow and takes minLabel.
  //  Icons that sit inside a badge went from 8/9 to 12 so the glyph and its
  //  label are the same optical weight.
  //
  //  If a row overflows after a text change, widen the row — do not reach for a
  //  smaller size. That is exactly how the eleven sizes accumulated.
  // ─────────────────────────────────────────────────────────────────

  /// The one card shadow used by every card in the results column.
  ///
  /// It was inlined verbatim on some cards and simply absent on others, so the
  /// SUMMARY card floated while the hazard-map card directly above it sat flat —
  /// which reads as two different elevations for two things at the same level in
  /// the hierarchy. Deliberately shallow: on a plant floor in daylight a heavy
  /// drop shadow just muddies the card edge, and the 1px border is doing the real
  /// separating work.
  static BoxShadow _cardShadow(SL sl) => BoxShadow(
      color: Colors.black.withOpacity(sl.isDark ? 0.15 : 0.04),
      blurRadius: 6,
      offset: const Offset(0, 2));

  Widget _emptyView(SL sl) {
    // sl.surface, not a local 0xFF252840. Five copies of that literal lived in
    // this file and it was a DIFFERENT dark surface from AppColors.darkCard that
    // sl.surface returns, so adjacent cards in one scrolling column sat on two
    // different greys. Moving to the token also measurably improves every
    // foreground on these cards, because darkCard (0xFF171F2C) is darker than the
    // literal was: text4 goes 4.15 -> 4.77:1, crossing the AA floor it was failing,
    // and redBeacon/accentBeacon land on 5.98/5.55:1 — the exact figures their own
    // comments in main.dart claim, since both were calibrated ON darkCard.
    final cardBg = sl.surface;
    if (!_mamrOn) {
      // Plain AI Hazard Scan — no area picker, no "Write observation".
      return Column(children: [..._aiCaptureChildren(sl, cardBg)]);
    }
    return Column(children: [
      _mamrPicker(),
      const SizedBox(height: 12),
      _modeSwitch(sl),
      const SizedBox(height: 12),
      if (_manualMode) _manualForm(sl) else ..._aiCaptureChildren(sl, cardBg),
    ]);
  }

  /// The AI photo-scan inputs (the original empty view).
  List<Widget> _aiCaptureChildren(SL sl, Color cardBg) => [
      GestureDetector(
        onTap: () => _pickImage(ImageSource.camera),
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: cardBg,
            border: Border.all(
                color: AppColors.accent.withOpacity(0.3), width: 2),
            borderRadius: BorderRadius.circular(14),
            boxShadow: [BoxShadow(
              color: Colors.black.withOpacity(sl.isDark ? 0.2 : 0.04),
              blurRadius: 8, offset: const Offset(0, 2))]),
          child: Column(children: [
            Container(
              width: 64, height: 64,
              decoration: BoxDecoration(
                color: AppColors.accent.withOpacity(sl.isDark ? 0.18 : 0.10),
                shape: BoxShape.circle),
              child: Icon(Icons.add_a_photo_outlined,
                  size: 32, color: sl.accentText)),
            const SizedBox(height: 12),
            Text('Capture workplace photo',
              style: TextStyle(color: sl.text1, fontSize: 14,
                  fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('AI detects hazards & marks them on photo',
              style: TextStyle(color: sl.text3, fontSize: 11)),
            const SizedBox(height: 12),
            Wrap(spacing: 6, runSpacing: 4, children: [
              _featureTag(Icons.center_focus_strong_outlined, 'Bbox mapping', sl),
              _featureTag(Icons.gavel_rounded, 'IS 14489', sl),
              _featureTag(Icons.factory_outlined, 'WSA 13', sl),
              _featureTag(Icons.picture_as_pdf_outlined, 'PDF export', sl),
              _featureTag(Icons.cloud_done_outlined, 'Cloud sync', sl),
            ]),
          ])),
      ),
      const SizedBox(height: 12),
      VoiceTextField(
        controller: _locationController,
        label: 'Location',
        hint: 'e.g. BF-2 Cast House, Bay 4',
        maxLines: 1,
      ),
      const SizedBox(height: 12),
      // Scene context. Deliberately placed BEFORE the capture buttons so it is
      // filled while the observer is still looking at the area, not afterwards
      // from memory — and so it is already available on the very first analysis
      // rather than only on a re-analyse.
      VoiceTextField(
        controller: _contextController,
        label: 'What is in the picture? (optional)',
        hint: 'e.g. rooftop sheet replacement at 12 m — no edge protection',
        // 3 lines: enough for a sentence of context without turning into an
        // incident-description box. Dictation fills it fastest with gloves on,
        // which is why this is a VoiceTextField and not a bare TextField.
        maxLines: 3,
      ),
      const SizedBox(height: 6),
      _contextHelp(sl),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(child: ElevatedButton.icon(
          onPressed: () => _pickImage(ImageSource.camera),
          icon: const Icon(Icons.camera_alt, size: 14, color: Colors.white),
          label: const Text('Camera', style: TextStyle(
              color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.accent,
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: AppColors.accentDark, width: 2))),
        )),
        const SizedBox(width: 8),
        Expanded(child: OutlinedButton.icon(
          onPressed: () => _pickImage(ImageSource.gallery),
          // accentText (lifted indigo on dark), not raw accent: #4F5BD5 text
          // on the dark surface was ~3:1 and hard to read.
          icon: Icon(Icons.photo_library,
              size: 14, color: sl.accentText),
          label: Text('Gallery', style: TextStyle(
              color: sl.accentText, fontSize: 12,
              fontWeight: FontWeight.w600)),
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: AppColors.accent, width: 2),
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10))),
        )),
      ]),
      const SizedBox(height: 14),
      _infoBox(sl),
    ];

  // ═══════════════════════════════════════════════════════════════
  //  WRITE OBSERVATION — manual MAMR entry, works offline (2026-10-16)
  //
  //  The AI scan needs a network round-trip, and on a shop floor there often
  //  is none. This path files the SAME kind of MAMR record — same area,
  //  responsible person, auto-assignment, target date and closing loop — from
  //  a typed observation and an optional photo that is only an ATTACHMENT:
  //  nothing analyses it, so it carries no hazard rows, no AI confidence and
  //  no L×S matrix. `entryMode: 'MANUAL'` is what tells the PDF and the detail
  //  screen to word it as an observer's report rather than an AI assessment.
  //  Saved locally first; SyncService queues the upload until a connection.
  // ═══════════════════════════════════════════════════════════════

  /// Mode switch under the area picker: AI photo scan | Write observation.
  Widget _modeSwitch(SL sl) {
    Widget seg(bool manual, IconData icon, String label) {
      final on = _manualMode == manual;
      return Expanded(child: Material(
        color: on
            ? AppColors.accent.withOpacity(sl.isDark ? 0.28 : 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => _manualMode = manual),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 16, color: on ? sl.accentText : sl.text3),
              const SizedBox(width: 6),
              Flexible(child: Text(label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: on ? sl.accentText : sl.text3,
                      fontSize: 12.5,
                      fontWeight: on ? FontWeight.w800 : FontWeight.w600))),
            ]),
          ),
        ),
      ));
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: sl.surface,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: sl.border)),
        child: Row(children: [
          seg(false, Icons.auto_awesome_rounded, 'AI photo scan'),
          const SizedBox(width: 4),
          seg(true, Icons.edit_note_rounded, 'Write observation'),
        ]),
      ),
      if (_online == false) ...[
        const SizedBox(height: 8),
        Row(children: [
          Icon(Icons.cloud_off_rounded, size: 14, color: sl.amberText),
          const SizedBox(width: 6),
          Expanded(child: Text(
            _manualMode
                ? 'You are offline. The observation is saved on this phone and '
                  'uploads by itself when the connection returns.'
                : 'You are offline. The AI scan needs internet; use '
                  '"Write observation" instead.',
            style: TextStyle(color: sl.amberText, fontSize: 11.5,
                height: 1.35, fontWeight: FontWeight.w600))),
        ]),
      ],
    ]);
  }

  Widget _manualForm(SL sl) {
    final sevs = _severities;
    Widget label(String t) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(t.toUpperCase(), style: TextStyle(
          color: sl.text3, fontSize: SLText.minBadge,
          fontWeight: FontWeight.w700, letterSpacing: 0.6)));

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      VoiceTextField(
        controller: _locationController,
        label: 'Location',
        hint: 'e.g. BF-2 Cast House, Bay 4',
        maxLines: 1,
      ),
      const SizedBox(height: 12),
      VoiceTextField(
        controller: _obsCtrl,
        label: 'Observation *',
        hint: 'What did you see? e.g. Guard missing on conveyor 3 tail pulley; '
            'workers pass within reach.',
        maxLines: 5,
      ),
      const SizedBox(height: 12),
      label('Severity *'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final s in sevs)
          _sevChoice(sl, s),
      ]),
      const SizedBox(height: 12),
      VoiceTextField(
        controller: _manualActionCtrl,
        label: 'Immediate action taken (optional)',
        hint: 'e.g. Area barricaded, supervisor informed',
        maxLines: 2,
      ),
      const SizedBox(height: 12),
      label('Photo (optional, attached as it is)'),
      if (_manualPhoto == null)
        Row(children: [
          Expanded(child: OutlinedButton.icon(
            onPressed: () => _pickManualPhoto(ImageSource.camera),
            icon: Icon(Icons.camera_alt_outlined, size: 15, color: sl.accentText),
            label: Text('Camera', style: TextStyle(color: sl.accentText,
                fontSize: 12, fontWeight: FontWeight.w600)),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: AppColors.accent, width: 1.5),
              padding: const EdgeInsets.symmetric(vertical: 11),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10))),
          )),
          const SizedBox(width: 8),
          Expanded(child: OutlinedButton.icon(
            onPressed: () => _pickManualPhoto(ImageSource.gallery),
            icon: Icon(Icons.photo_library_outlined, size: 15,
                color: sl.accentText),
            label: Text('Gallery', style: TextStyle(color: sl.accentText,
                fontSize: 12, fontWeight: FontWeight.w600)),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: AppColors.accent, width: 1.5),
              padding: const EdgeInsets.symmetric(vertical: 11),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10))),
          )),
        ])
      else
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.memory(_manualPhoto!, width: 132, height: 99,
                fit: BoxFit.cover)),
          const SizedBox(width: 10),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Photo attached', style: TextStyle(color: sl.text1,
                  fontSize: 12.5, fontWeight: FontWeight.w700)),
              Text('Not analysed by AI. It is printed in the report as the '
                  'observer\'s photo.',
                  style: TextStyle(color: sl.text3, fontSize: 11, height: 1.35)),
              Wrap(spacing: 4, children: [
                TextButton(
                    onPressed: () => _pickManualPhoto(ImageSource.camera),
                    child: const Text('Retake')),
                TextButton(
                    onPressed: () => setState(() => _manualPhoto = null),
                    child: Text('Remove',
                        style: TextStyle(color: sl.redText))),
              ]),
            ])),
        ]),
      const SizedBox(height: 16),
      SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: _manualSaving ? null : _saveManual,
          icon: _manualSaving
              ? const SizedBox(width: 14, height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.save_rounded, size: 16, color: Colors.white),
          label: Text(_manualSaving ? 'Saving…' : 'Save observation & create PDF',
              style: const TextStyle(color: Colors.white, fontSize: 13,
                  fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.accent,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: AppColors.accentDark, width: 2))),
        ),
      ),
      const SizedBox(height: 6),
      Text('Saved on this device straight away, and assigned to the area\'s '
          'responsible person. Works without internet.',
          style: TextStyle(color: sl.text4, fontSize: 11, height: 1.35)),
    ]);
  }

  /// One severity choice. Hand-built rather than a ChoiceChip: under
  /// Material 3 the chip paints its own selected tint over `selectedColor`,
  /// so the chosen level came out grey instead of in its risk colour.
  Widget _sevChoice(SL sl, String s) {
    final c = _sevChipColor(s);
    final on = _manualSeverity == s;
    return Material(
      color: on ? c : c.withOpacity(sl.isDark ? 0.10 : 0.06),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: c.withOpacity(on ? 1 : 0.6), width: 1.2)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _manualSeverity = s),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (on) ...[
              const Icon(Icons.check_rounded, size: 14, color: Colors.white),
              const SizedBox(width: 4),
            ],
            Text(s.toUpperCase(), style: TextStyle(
                color: on ? Colors.white : sl.text2,
                fontSize: 12, fontWeight: FontWeight.w800)),
          ]),
        ),
      ),
    );
  }

  Color _sevChipColor(String s) {
    switch (s.toUpperCase()) {
      case 'CRITICAL': return AppColors.crit;
      case 'HIGH':     return AppColors.red;
      case 'MEDIUM':
      case 'MODERATE': return AppColors.amber;
      case 'LOW':      return AppColors.green;
      default:         return AppColors.accent;
    }
  }

  Future<void> _pickManualPhoto(ImageSource source) async {
    // ★ 2026-10-30: respect the user's camera choice (My Profile).
    if (source == ImageSource.camera &&
        !await DevicePermissions.guard(context, DeviceFeature.camera)) {
      return;
    }
    try {
      final f = await ImagePicker().pickImage(
          source: source, maxWidth: 1600, maxHeight: 1600, imageQuality: 80);
      if (f == null) return;
      final raw = await f.readAsBytes();
      final bytes = ActionPhoto.compress(raw);
      if (mounted) setState(() => _manualPhoto = bytes);
    } catch (e) {
      _snack('Could not open the camera: $e', AppColors.red);
    }
  }

  Future<void> _saveManual() async {
    if (_manualSaving) return;
    final area = _mamrArea;
    if (area == null) {
      _snack(
          _mamrReg.isEmpty
              ? 'MAMR areas are not set up for ${_mamrPlant.isEmpty ? 'your plant' : _mamrPlant} — contact your SED.'
              : 'Choose the MAMR area first (top of the page).',
          const Color(0xFFD97706));
      if (_scrollController.hasClients) {
        _scrollController.animateTo(0,
            duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
      }
      return;
    }
    final obs = _obsCtrl.text.trim();
    if (obs.runes.length < 10) {
      _snack('Write the observation (at least a short sentence).',
          const Color(0xFFD97706));
      return;
    }
    final sev = _manualSeverity;
    if (sev == null) {
      _snack('Choose the severity.', const Color(0xFFD97706));
      return;
    }

    setState(() => _manualSaving = true);
    try {
      final user = await LocalDB.getCurrentUser() ?? {};
      final now = DateTime.now();
      final id = now.millisecondsSinceEpoch.toString();
      final photo = _manualPhoto;
      // Headline: the first sentence of what the observer wrote.
      var finding = obs.split(RegExp(r'[\n.!?।]')).first.trim();
      if (finding.isEmpty) finding = obs;
      if (finding.length > 90) finding = '${finding.substring(0, 87)}...';

      // Best-effort GPS. Satellite fixes need no internet; capped so a
      // basement with no fix never holds up the save.
      LocationData? gps;
      try {
        gps = await GeoService.getCurrentLocation()
            .timeout(const Duration(seconds: 6));
      } catch (_) {}

      final scores = await AdminMasterData.getSeverityScores();
      final loc = _locationController.text.trim();
      final action = _manualActionCtrl.text.trim();
      final inc = <String, dynamic>{
        'id':              id,
        'title':           'MAMR: ${area.area}',
        'plant':           _mamrPlantLabel.isNotEmpty
                           ? _mamrPlantLabel
                           : (user['plant']?.toString() ?? ''),
        'dept':            area.dept,
        'reporterDept':    user['department']?.toString() ?? '',
        'location':        loc.isNotEmpty ? loc : '${area.dept} · ${area.area}',
        'severity':        sev,
        'overallRisk':     sev,
        'wsaCategory':     '',
        'obsType':         'N/A',
        'summary':         obs,
        'desc':            obs,
        'immediateAction': action,
        // See the MAMR note in _buildIncident: the type stays AI_SCAN and the
        // row is told apart by mamrAreaId; entryMode says nobody's AI read it.
        'type':            'AI_SCAN',
        'entryMode':       'MANUAL',
        'status':          _firstStatus,
        'date':            now.toIso8601String(),
        'reportedBy':      user['name']?.toString() ?? Branding.defaultReporter,
        'reportedByPno':   user['pno']?.toString() ?? '',
        'people':          '0',
        'hazards':         jsonEncode(const []),
        'riskScore':       AdminMasterData.scoreFromMap(scores, sev),
        'confidence':      100,
        'mamrAreaId':      area.id,
        'mamrDept':        area.dept,
        'mamrArea':        area.area,
        'mamrResponsible': area.responsibleSnapshot(),
        'mamrFinding':     finding,
        'targetDate':      MamrDeadlines.targetFor(now, sev),
      };
      final owner = area.persons.where((p) => p.isLinked).toList();
      if (owner.isNotEmpty) {
        inc['assignedTo'] = owner.first.username;
        inc['assignedToName'] = owner.first.name;
        inc['assignedAt'] = now.toIso8601String();
        CaseWorkflow.log(inc, user: user, event: 'assigned',
            role: 'Auto (area owner)', to: owner.first.name);
      }
      if (gps != null && gps.isValid) {
        inc['latitude'] = gps.latitude;
        inc['longitude'] = gps.longitude;
        inc['locationAccuracy'] = gps.accuracy;
        inc['locationAddress'] = gps.address;
        inc['locationTimestamp'] = gps.timestamp.toIso8601String();
      }
      if (photo != null) {
        inc['imageHash'] = _computeHash(photo);
        inc['thumbnailBase64'] = _generateThumbnail(photo);
        if (!kIsWeb) {
          try {
            final ref = await ImageStorage.saveImage(id, photo);
            if (ref != null) inc['imageRef'] = ref;
          } catch (_) {}
        }
        // Web (no file system), or a failed file write: keep it inline.
        if (inc['imageRef'] == null) inc['imageBase64'] = base64Encode(photo);
      }

      await LocalDB.saveIncident(inc);
      final uploadResult = SyncService.pushIncident(inc).catchError((e) {
        debugPrint('AiScanTab: manual push failed for $id: $e');
        return false;
      });
      final pdfBytes = _pdfBytesFor(inc, user, image: photo);
      _uploadPdfBackground(inc, user, image: photo, prebuilt: pdfBytes);
      AssignmentNotifications.refresh().catchError((_) {});

      if (!mounted) return;
      _lastManualPhoto = photo;
      setState(() {
        _manualSaving = false;
        _obsCtrl.clear();
        _manualActionCtrl.clear();
        _manualSeverity = null;
        _manualPhoto = null;
      });
      _showSaveSuccessDialog(inc, uploadResult, pdfBytes);
    } catch (e) {
      if (mounted) {
        setState(() => _manualSaving = false);
        _snack('Could not save: $e', AppColors.red);
      }
    }
  }

  /// Download (or, on a phone, open the share sheet for) the PDF of [incident].
  Future<void> _downloadPdf(Map<String, dynamic> incident) async {
    _snack('Preparing PDF report...', AppColors.accent);
    try {
      await PdfExport.downloadOrShareIncident(
        incident: incident,
        reporterName: incident['reportedBy']?.toString() ?? Branding.defaultReporter,
        reporterPno: incident['reportedByPno']?.toString() ?? '',
        imageBytes: _imageFor(incident),
      );
    } catch (e) {
      if (mounted) _snack('Could not create the PDF: $e', AppColors.red);
    }
  }

  /// The photo that belongs to [incident]: a manual entry's attachment, or
  /// the scanned image. Never the other one — a stale scan photo must not be
  /// printed on a manual report.
  Uint8List? _imageFor(Map<String, dynamic> incident) =>
      incident['entryMode'] == 'MANUAL' ? _lastManualPhoto : _imageBytes;

  /// Explains what the context box is for, with the two examples that matter.
  ///
  /// Worth the space: an empty optional box gets left empty because nobody can
  /// tell what it would change. Naming the failure it prevents — a rooftop read
  /// as a floor, a gas cylinder read as generic — is what makes people fill it.
  ///
  /// 11px on `sl.text4`, the exact pairing already used by the capture card's
  /// subtitle above. Not 10px: that is the warn floor in tools/audit_contrast.py
  /// and there is no reason to spend a warning on a hint line.
  Widget _contextHelp(SL sl) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(Icons.lightbulb_outline_rounded, size: 13, color: sl.text4),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          'Helps the AI read the scene correctly — a roof read as a floor, or '
          'an oxygen cylinder read as an ordinary one, changes the hazard '
          'completely. Say where you are standing, what the job is, or what is '
          'stored there. Leave it blank and the AI judges from the photo alone.',
          style: TextStyle(color: sl.text4, fontSize: 11, height: 1.35),
        ),
      ),
    ],
  );

  /// Capability chip on the empty capture card.
  ///
  /// 2026-10-05 (user: "the colour combination for the text is not good"):
  /// label, emoji and outline were all the primary indigo #4F5BD5 on the dark
  /// card, about 3:1 contrast, and the emoji came out as flat indigo blobs on
  /// web. Now the label is neutral text2 (about 12:1 on dark), the icon is a
  /// Material icon in the lifted accent (accentText), and the chip is a quiet
  /// neutral pill, so the chips read as information rather than as links.
  Widget _featureTag(IconData icon, String label, SL sl) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: sl.isDark
          ? Colors.white.withOpacity(0.05)
          : AppColors.accent.withOpacity(0.06),
      borderRadius: BorderRadius.circular(99),
      border: Border.all(color: sl.isDark
          ? Colors.white.withOpacity(0.10)
          : AppColors.accent.withOpacity(0.18))),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 13, color: sl.accentText),
      const SizedBox(width: 5),
      Text(label, style: TextStyle(
          color: sl.text2, fontSize: SLText.minBadge,
          fontWeight: FontWeight.w600)),
    ]));

  Widget _analyzingView() => Container(
    // Taller than the old 160: the bar, the phase caption and the elapsed
    // counter do not fit under a spinner in 160px, and clipping the caption
    // would lose the one line that explains a long wait.
    height: 210,
    decoration: BoxDecoration(
      color: SL.of(context).card2,
      borderRadius: BorderRadius.circular(12),
      image: _imageBytes != null ? DecorationImage(
          image: MemoryImage(_imageBytes!),
          fit: BoxFit.cover) : null),
    child: Container(
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.55),
        borderRadius: BorderRadius.circular(12)),
      child: Center(child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
        // The spinner stays above the bar. It is the only element that keeps
        // moving smoothly once the time-based bar has slowed to a crawl on a
        // long run, and a still screen reads as a crash.
        const SizedBox(width: 26, height: 26,
          child: CircularProgressIndicator(strokeWidth: 3,
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.accent))),
        const SizedBox(height: 12),
        AnalysisProgress(
          accent: AppColors.accent,
          title: _step.isEmpty ? 'Analysing the photo' : _step,
          // From the job, not from this widget's first build: re-entering the
          // tab 40s into a scan must not show the counter restarting at zero,
          // which reads as "it started over".
          startedAt: ScanJobs.adoptable(ScanJobKind.hazardScan)?.startedAt,
        ),
      ]))));

  /// Sort rank for hazard severity — 0 = most severe. Derived from the admin's
  /// severity list (which is stored least-severe-first), so a renamed or added
  /// level still sorts in the right place instead of all collapsing to last.
  Map<String, int> get _sevOrder {
    final ordered = _severities.reversed.toList();
    return {
      for (var i = 0; i < ordered.length; i++) ordered[i].toUpperCase(): i,
    };
  }

  /// Small pill showing whether the analysis came from the live online AI
  /// or the offline knowledge-base fallback. Reads the flags GeminiVision
  /// attaches to every result (`_isOnline`, `_offline_reason`, `_fromCache`).
  Widget _analysisSourceBadge(SL sl) {
    final online     = _result?['_isOnline'] == true;
    final fromCache  = _result?['_fromCache'] == true;
    final reason     = _result?['_offline_reason']?.toString() ?? '';
    // Cause-specific advice from GeminiVision._offlineFallback. Falls back to
    // the old connectivity wording only when no hint was supplied, because
    // telling someone to "connect to the internet" when the real cause is a
    // spent daily AI allowance sends them chasing a signal problem that does
    // not exist.
    final hint       = _result?['_offline_hint']?.toString() ?? '';

    final Color color = online ? AppColors.green : AppColors.amber;
    final IconData icon = online
        ? Icons.cloud_done_outlined
        : Icons.cloud_off_outlined;
    final String label = online
        ? (fromCache ? 'Online AI Analysis (cached)' : 'Online AI Analysis')
        : 'Not Analysed — AI unavailable';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Row(children: [
        Icon(icon, color: color, size: 16),
        const SizedBox(width: 8),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
              style: TextStyle(color: sl.textOn(color), fontSize: 11, fontWeight: FontWeight.w700)),
            // Say plainly what "cached" means, because otherwise a stored
            // analysis is indistinguishable from a fresh one and there is no
            // clue that a second opinion is even possible.
            if (online && fromCache) Text(
              'This photo was analysed before, so the saved report is shown '
              'to keep repeat scans consistent. No AI ran just now.',
              style: TextStyle(color: sl.text3, fontSize: SLText.minLabel, fontWeight: FontWeight.w500)),
            if (!online) Text(
              [
                // Lower-cased at the join, not at the source: the reason is
                // spliced mid-sentence after "because", and a capitalised
                // fragment ("...because No internet connection.") reads like a
                // bug. Guarding here means a future call site cannot reintroduce
                // it by passing a sentence-cased string.
                reason.isNotEmpty
                    ? 'This photo was not assessed because '
                        '${reason[0].toLowerCase()}${reason.substring(1)}.'
                    : 'This photo was not assessed.',
                hint.isNotEmpty
                    ? hint
                    : 'Connect to the internet and rescan.',
              ].join(' '),
              style: TextStyle(color: sl.text3, fontSize: SLText.minLabel, fontWeight: FontWeight.w500)),
          ],
        )),
        // Second opinion. Offered on ANY successful analysis, not just a cached
        // one: the photo whose first scan came back weak is exactly the one
        // needing a re-run, and gating on `fromCache` would have forced that user
        // to reset, re-pick the same photo to be served the poor answer back, and
        // only then be allowed to question it. Withheld only once the report is
        // saved — re-running then would leave the stored incident disagreeing
        // with the screen, and the edit-diff feedback loop compares against the
        // analysis captured at save time.
        if (online && !_isSaved)
          TextButton.icon(
            onPressed: _analyzing ? null : () => _confirmReanalyse(),
            icon: const Icon(Icons.refresh_rounded, size: 14),
            label: const Text('Re-analyse',
                style: TextStyle(fontSize: SLText.minLabel, fontWeight: FontWeight.w700)),
            style: TextButton.styleFrom(
              // textOn, not the bare fill colour: AppColors.green measures
              // 2.54:1 on white, which main.dart forbids for text.
              foregroundColor: sl.textOn(color),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
      ]),
    );
  }

  Widget _resultView(SL sl) {
    final overallRisk = _overallRisk;
    // The headline figure: likelihood × severity, 1–25. The 0–100 `_riskScore`
    // is still written to the saved row, it is just no longer displayed here.
    final matrixScore = _matrixScore;
    // 0, not 75. The old default invented a confidence figure for a report that
    // never reported one, and once the likelihood is derived from this number
    // the fabrication becomes visible and self-contradicting: the card printed
    // "— /25 · NOT RATED" (likelihood derived from an absent confidence) directly
    // above "75% confidence". The derived likelihood reads the SAME field with
    // the SAME default — see `_derivedLikelihood` — so the two can no longer
    // disagree, and a genuinely missing confidence now reads as 0%, which is
    // what it is.
    final confidence  = _result!['confidence']   ?? 0;
    final summary     = _result!['summary']?.toString() ?? '';
    final hazards     = List<dynamic>.from((_result!['hazards'] as List?) ?? []);
    // Sort hazards most-severe-first, using the admin's severity order.
    // Unknown levels sort last rather than being treated as MEDIUM.
    final sevOrder = _sevOrder;
    final unknownRank = sevOrder.length;
    hazards.sort((a, b) {
      final sa = sevOrder[(a as Map)['severity']?.toString().toUpperCase() ?? ''] ?? unknownRank;
      final sb = sevOrder[(b as Map)['severity']?.toString().toUpperCase() ?? ''] ?? unknownRank;
      return sa.compareTo(sb);
    });
    // False only on the offline/failed path. When the image was never analysed
    // there is nothing to rate, so the OVERALL RISK card and the hazard table
    // are both suppressed — see GeminiVision._offlineFallback for why.
    final analysed    = _result!['_imageAnalysed'] != false;
    // Roll-up written by HazardValidator. Absent means the report was never
    // validated (an older cached scan, or validation itself failed) — which must
    // look different from "validated and clean", so the strip is simply omitted
    // rather than shown with zeroes.
    final rawValidation = _result!['validation'];
    final validation = rawValidation is Map
        ? Map<String, dynamic>.from(rawValidation)
        : null;
    final riskColor   = _sevColor(overallRisk);
    // ── TWO COLOURS PER BAND, AND THEY ARE NOT INTERCHANGEABLE ───────────────
    //
    // `_sevColor` returns AppColors.crit/red/cyan/green — tokens tuned as chip
    // FILLS. Used as text they measure 2.1–4.4:1, under the 4.5:1 AA floor, and
    // this card was doing exactly that: the score, the "/25" and the band word
    // were all painted in the fill token. On a plant floor, at arm's length, in
    // gloves, that is a safety problem rather than a cosmetic one.
    //
    // So: `*Fill` paints surfaces (the rail, the matrix cells, a pill wash) and
    // `*Ink` paints anything with a shape you have to read. `sl.textOn` maps a
    // fill to the matching readable token for the current theme and fails safe
    // to `text1` on anything it does not recognise. See lib/main.dart.
    //
    // Both are taken from the MATRIX band, never from `overallRisk`, so nothing
    // framing the figure can contradict it. An unrated scan is neutral grey, not
    // green: it has not been judged safe, it has not been judged.
    final matrixFill = matrixScore == 0 ? sl.border : _sevColor(_matrixBand);
    final matrixInk  = matrixScore == 0
        ? sl.text4
        : sl.textOn(_sevColor(_matrixBand));
    final riskInk    = sl.textOn(riskColor);
    // Same test the overlay uses to decide what to draw (2026-10-21).
    final hasBbox     = hazards.any(
        (h) => h is Map && HazardQuality.drawableBox(h) != null);
    // The shared card surface — see the note in `_emptyView`.
    final cardBg      = sl.surface;

    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [

      // MAMR area + category — editable until saved, so a photo taken first
      // can still be tagged before filing.
      _mamrPicker(compact: true),
      if (_mamrOn) const SizedBox(height: 12),

      // ★ Online/offline source badge — makes it obvious whether this report
      // came from the live AI or the offline knowledge-base fallback.
      _analysisSourceBadge(sl),

      // 2026-10-04: the green "Saved & synced to Sheets · View Sheet →" strip
      // was removed. It was a leftover from the Google Sheets backend: it showed
      // whenever the report was saved locally (`_isSaved`), whether or not the
      // upload had worked, and the link opened a legacy spreadsheet. The real
      // upload outcome is already reported in the save dialog.

      if (_imageBytes != null) ...[
        Container(
          constraints: const BoxConstraints(maxHeight: 320),
          decoration: BoxDecoration(
            color: sl.isDark
                ? const Color(0xFF1A1D2E)
                : const Color(0xFFF8F9FB),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: sl.border.withOpacity(0.35)),
          ),
          padding: const EdgeInsets.all(4),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: HazardAnnotatedImage(
                imageBytes: _imageBytes!,
                hazards: hazards,
                lofCheck: _result?[LineOfFireGeometry.kCheckKey],
                onHazardTap: _onBboxTap),
          ),
        ),

        // ✅ NEW: Hazard Map Legend — numbered chips below the image.
        // Each chip = number + severity colour + hazard name.
        // Tapping a chip highlights that hazard's row in the table below,
        // exactly like tapping the corresponding box on the image.
        // Also shown when there is a line of fire but no bounding boxes: the
        // arrow would otherwise appear on the image with nothing explaining it.
        if (hasBbox || _lofPick(hazards) != null) ...[
          const SizedBox(height: 8),
          _hazardLegendStrip(hazards, sl),
        ],
        const SizedBox(height: 10),
      ],

      // ★ The headline figure is the 5×5 MATRIX score, out of 25 — likelihood ×
      // severity, the number a plant risk register is written in. It replaced
      // the 0–100 score that used to fill this circle. The 0–100 figure is not
      // gone: it still governs the stored row and the plant averages (see
      // `_buildIncident`), it is simply no longer what the officer reads here,
      // because two scales competing for the same headline is how a report ends
      // up arguing with itself.
      //
      // The band chip, the circle and the card border all take their colour and
      // their word from `_matrixScore` itself, so the number and the label
      // beside it cannot disagree. `overallRisk` keeps its own line in its own
      // severity colour: it is the worst hazard's level, a different claim from
      // the matrix band, and collapsing the two would lose one of them.
      // ── LAYOUT NOTES ─────────────────────────────────────────────────────
      //
      // The surface is NEUTRAL and the band colour arrives in exactly three
      // places: the left rail, the matrix cells, and the ink on the two words
      // you are meant to read. The previous version washed the whole card in
      // the severity colour at 0.06 and outlined it 2px, so a routine scan
      // looked like an alarm and a genuine CRITICAL had nothing left to
      // escalate with. A tinted card surface is also the documented way to
      // break every foreground sitting on it without the contrast audit
      // noticing — it scores tokens against the two global backgrounds, never
      // against a local card fill.
      //
      // Nothing here is below the SLText floors (12 label / 13 body / 11
      // badge). The card used to set the eyebrow at 9px and the "/25" at 8px.
      // Those floors exist for a 45-year-old fitter reading a phone at arm's
      // length in gloves, which is the actual audience.
      if (analysed) Container(
        decoration: BoxDecoration(
          color: sl.surface,
          // SLRadius.md, like every other card here — this was .lg (16) while its
          // neighbours were 12 and 10, so the most important card on the page was
          // also the one that looked like it came from a different screen.
          borderRadius: BorderRadius.circular(SLRadius.md),
          border: Border.all(
            color: matrixScore == 0 ? sl.border : matrixFill.withOpacity(0.45)),
          boxShadow: [_cardShadow(sl)]),
        // IntrinsicHeight, and it is not optional. `stretch` sizes the rail from
        // the Row's incoming max height, and this card sits in a scrolling
        // Column where that is unbounded — a 4px Container told to be infinitely
        // tall. IntrinsicHeight bounds the Row to the height its content
        // actually wants first. A non-uniform Border(left: 4px) would express
        // the same rail with no wrapper, but Flutter forbids borderRadius on a
        // non-uniform border, and square corners here would not match any other
        // card in the app.
        child: IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // The one piece of chrome that carries the alarm. Full-bleed height,
          // so the band is legible from a scroll-past without reading a word.
          Container(
            width: 4,
            decoration: BoxDecoration(
              color: matrixFill,
              borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(3)))),
          Expanded(child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
              Text('Initial risk estimate', style: TextStyle(
                color: sl.text4, fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // ── The instrument ──────────────────────────────────────────
                // A 5×5 grid, the score, and the score's name. One self-
                // contained unit, because that is the artefact this number
                // comes from — the matrix pinned to every plant noticeboard.
                // It replaced a big number in a coloured circle, which asserts
                // a rating without showing where it sits or how close it is to
                // the next band up.
                SizedBox(width: 76, child: Column(children: [
                  _matrixGrid(
                    likelihood: _matrixLikelihood,
                    severity: _matrixSeverityRating,
                    sl: sl),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                    // "—", not "0". An unrated scan has not been judged low; it
                    // has not been judged. See the doc on `_matrixScore`.
                    Text(matrixScore == 0 ? '—' : '$matrixScore',
                      style: TextStyle(
                        color: matrixInk, fontSize: 32, height: 1,
                        fontWeight: FontWeight.w800, letterSpacing: -1)),
                    Text(' /25', style: TextStyle(
                      color: sl.text4, fontSize: 12,
                      fontWeight: FontWeight.w600)),
                  ]),
                  Text('Risk score', style: TextStyle(
                    color: sl.text4, fontSize: 12, fontWeight: FontWeight.w600)),
                ])),
                const SizedBox(width: 14),
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                  // Wrap, not Row: "CRITICAL" at 19pt beside a "Worst hazard"
                  // pill overflows on a narrow phone, and a Row would clip the
                  // pill rather than move it to a second line.
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                    Text(matrixScore == 0 ? 'Not rated' : _matrixBand,
                      style: TextStyle(
                        color: matrixInk, fontSize: 19,
                        fontWeight: FontWeight.w800, letterSpacing: 0.2)),
                    // The worst hazard's own severity, shown only when it is a
                    // different word from the matrix band — printing "MEDIUM"
                    // twice in two colours teaches the reader nothing, while
                    // hiding a genuine divergence would hide the more serious
                    // of the two.
                    if (matrixScore != 0 && overallRisk.toUpperCase() != _matrixBand)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: riskColor.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(SLRadius.sm),
                          border: Border.all(
                              color: riskColor.withOpacity(0.55))),
                        child: Text('Worst hazard: $overallRisk',
                          style: TextStyle(color: riskInk, fontSize: 11,
                              fontWeight: FontWeight.w700))),
                  ]),
                  const SizedBox(height: 6),
                  // The verify count is stated separately and never added into
                  // the hazard count: "0 hazards" under a photo the AI plainly
                  // had something to say about reads as a failure, and "3
                  // hazards" would be the false claim this whole feature exists
                  // to prevent.
                  Text('${hazards.length} hazards'
                      '${_verifyOnSiteItems().isEmpty ? '' : ' · ${_verifyOnSiteItems().length} to verify'}'
                      ' · $confidence% confidence',
                    style: TextStyle(color: sl.text3, fontSize: 12)),
                  if (validation != null) _validationStrip(validation, sl),
                  if (hasBbox)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('Tap a box on the photo to jump to its row',
                        style: TextStyle(
                            color: sl.accentText, fontSize: 11))),
                ])),
              ]),

              const SizedBox(height: 14),
              Container(height: 1, color: sl.border),
              const SizedBox(height: 12),

              // The two axes, editable. Severity is pre-filled from the report;
              // likelihood is a proxy derived from the model's confidence and
              // says so until the officer moves it, because a photograph cannot
              // show how often anyone is exposed.
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(child: _matrixAxisPicker(
                  label: 'Likelihood',
                  value: _matrixLikelihood,
                  words: _kLikelihoodWords,
                  estimated: _matrixIsEstimate,
                  sl: sl,
                  onChanged: (v) => setState(() => _likelihoodOverride = v))),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text('×', style: TextStyle(
                    color: sl.text4, fontSize: 15,
                    fontWeight: FontWeight.w700))),
                Expanded(child: _matrixAxisPicker(
                  label: 'Severity',
                  value: _matrixSeverityRating,
                  words: _kSeverityWords,
                  estimated: false,
                  sl: sl,
                  onChanged: (v) => setState(() => _severityRatingOverride = v))),
              ]),
              const SizedBox(height: 10),
              // The arithmetic, written out. The officer can disagree with an
              // axis; they cannot disagree with a total whose factors are not
              // on the page.
              if (matrixScore != 0)
                Text('Risk score = $_matrixLikelihood × $_matrixSeverityRating'
                    ' = $matrixScore of 25',
                  style: TextStyle(color: matrixInk, fontSize: 12,
                      fontWeight: FontWeight.w700)),
              Padding(
                padding: EdgeInsets.only(top: matrixScore == 0 ? 0 : 4),
                child: Text(
                  matrixScore == 0
                      ? 'Set a likelihood and a severity to rate this scan.'
                      : _matrixIsEstimate
                          ? 'Likelihood is estimated from AI confidence. Confirm '
                              'it against exposure on site, then rate with your '
                              'approved plant risk matrix.'
                          : 'Rate with your approved plant risk matrix.',
                  style: TextStyle(color: sl.text4, fontSize: 12))),
            ]))),
        ]))),
      // The photograph is a general view, so every severity above it was capped
      // and the report says so before anyone acts on a number. Placed directly
      // under the risk card because it qualifies THAT number — a caveat further
      // down the page is a caveat nobody reads.
      if (analysed && _result!['_viewUninspectable'] == true) ...[
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            color: AppColors.amber.withOpacity(0.09),
            border: Border.all(color: AppColors.amber.withOpacity(0.55)),
            borderRadius: BorderRadius.circular(12)),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 1, right: 8),
              child: Icon(Icons.landscape_outlined,
                  size: 15, color: sl.amberText)),
            Expanded(child: Text(
              _result!['viewCaveat']?.toString().isNotEmpty == true
                  ? _result!['viewCaveat'].toString()
                  : HazardQuality.kUninspectableCaveat,
              // 11px, not 10.5: this caveat governs how every severity below it
              // should be read, so it must not be the smallest text on the card.
              style: TextStyle(color: sl.amberText, fontSize: 11,
                  height: 1.35, fontWeight: FontWeight.w500))),
          ])),
      ],
      if (analysed) const SizedBox(height: 10),

      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cardBg,
          border: Border.all(color: sl.border.withOpacity(0.4)),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [_cardShadow(sl)]),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          // 12/13, not 9/11. The risk card immediately above this sets its own
          // eyebrow at 12 and its band copy at 12, so a 9px eyebrow here made two
          // section headers at the same level of the hierarchy look like different
          // kinds of thing. Both sizes were also under the SLText floors, which
          // exist for a 45-year-old fitter reading a phone at arm's length in
          // gloves — the actual audience — not as a style preference.
          Text('SUMMARY', style: TextStyle(
            color: sl.text4, fontSize: SLText.minLabel,
            fontWeight: FontWeight.w700, letterSpacing: 0.9)),
          const SizedBox(height: SLSpace.sm),
          Text(summary, style: TextStyle(
            color: sl.text2, fontSize: SLText.minBody, height: 1.5)),
        ])),
      const SizedBox(height: 10),

      // No hazard table when the image was not analysed. The table used to be
      // filled with a generic steel-plant checklist on this path, which read as
      // findings about the photo — see GeminiVision._offlineFallback. An empty
      // state is the only honest thing to show.
      if (hazards.isNotEmpty)
        _hazardTable(hazards, sl)
      // An ANALYSED photo with no hazards is a clean frame, not a failure — see
      // GeminiVision/_isUsableResult, where accepting `hazards: []` was the fix
      // for a scan that failed every provider. Falling through to the "not
      // analysed" card below would undo that fix in the UI: the user would be
      // told to rescan a photo that was assessed correctly.
      else if (analysed)
        Container(
          padding: const EdgeInsets.all(16),
          margin: const EdgeInsets.only(bottom: 4),
          decoration: BoxDecoration(
            color: AppColors.green.withOpacity(0.06),
            border: Border.all(color: AppColors.green.withOpacity(0.4)),
            borderRadius: BorderRadius.circular(12)),
          child: Column(
            children: [
              Icon(Icons.verified_outlined, color: AppColors.green, size: 32),
              const SizedBox(height: 8),
              Text('No hazards identified',
                style: TextStyle(color: sl.text1, fontSize: 14,
                    fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(_verifyOnSiteItems().isEmpty
                    ? 'The AI assessed this photo and found no non-conformance. '
                        'Verify on site before treating the area as clear.'
                    : 'The AI assessed this photo and confirmed no '
                        'non-conformance. See the items to verify below.',
                textAlign: TextAlign.center,
                style: TextStyle(color: sl.text3, fontSize: 11, height: 1.4)),
            ]),
        )
      else
        Container(
          padding: const EdgeInsets.all(16),
          margin: const EdgeInsets.only(bottom: 4),
          decoration: BoxDecoration(
            color: AppColors.amber.withOpacity(0.06),
            border: Border.all(color: AppColors.amber.withOpacity(0.4)),
            borderRadius: BorderRadius.circular(12)),
          child: Column(
            children: [
              Icon(Icons.cloud_off_rounded, color: sl.amberText, size: 32),
              const SizedBox(height: 8),
              Text('This image was not analysed',
                style: TextStyle(color: sl.text1, fontSize: 14, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text('No hazards are listed because the AI never assessed this '
                  'photo. Tap "New" and rescan once you are back online.',
                textAlign: TextAlign.center,
                style: TextStyle(color: sl.text3, fontSize: 11, height: 1.4)),
            ]),
        ),

      // ── TO VERIFY ON SITE ────────────────────────────────────────────────
      // Findings the analysis itself said this frame could not confirm. Placed
      // BELOW the hazard table on purpose: it must read as a weaker class of
      // observation than anything in that table, and it must not compete with it
      // for the reader's first attention. Amber, mirroring the view caveat, and
      // never styled with a severity colour — a severity here would reassert the
      // very claim auditUnverifiable withdrew.
      if (_verifyOnSiteItems().isNotEmpty) ...[
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.amber.withOpacity(0.07),
            border: Border.all(color: AppColors.amber.withOpacity(0.5)),
            borderRadius: BorderRadius.circular(12)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.search_outlined, size: 15, color: sl.amberText),
                const SizedBox(width: 6),
                Expanded(child: Text(
                  'TO VERIFY ON SITE · ${_verifyOnSiteItems().length}',
                  style: TextStyle(color: sl.amberText, fontSize: SLText.minLabel,
                      fontWeight: FontWeight.w700, letterSpacing: 0.9))),
              ]),
              const SizedBox(height: 6),
              Text('Not counted as hazards. The AI stated it could not confirm '
                  'these from the photograph — check them at close range '
                  'before recording a finding.',
                style: TextStyle(color: sl.text3, fontSize: SLText.minLabel, height: 1.35)),
              const SizedBox(height: 8),
              for (var i = 0; i < _verifyOnSiteItems().length; i++)
                Padding(
                  padding: EdgeInsets.only(
                      bottom: i == _verifyOnSiteItems().length - 1 ? 0 : 7),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 16, child: Text('${i + 1}.',
                        style: TextStyle(color: sl.text4, fontSize: 11,
                            fontWeight: FontWeight.w700))),
                      Expanded(child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _str(_verifyOnSiteItems()[i]['name']).isEmpty
                                ? 'Observation ${i + 1}'
                                : _str(_verifyOnSiteItems()[i]['name']),
                            style: TextStyle(color: sl.text1, fontSize: 11.5,
                                fontWeight: FontWeight.w700, height: 1.3)),
                          if (_str(_verifyOnSiteItems()[i]['description'])
                              .isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              _str(_verifyOnSiteItems()[i]['description']),
                              style: TextStyle(color: sl.text3, fontSize: SLText.minLabel,
                                  height: 1.35)),
                          ],
                        ])),
                    ]),
                ),
            ]),
        ),
      ],
      const SizedBox(height: 12),

      // ── NOTHING LEAVES THIS SCREEN WHEN THE IMAGE WAS NEVER ANALYSED ─────
      //
      // 2026-09-21. The hazard table and the OVERALL RISK card were already
      // suppressed on `!analysed` (see above), but Review / Save / PDF / Share
      // stayed live, so a failed scan could still be filed and exported. The
      // report that prompted this carried "AI Vision models unavailable
      // (46503ms)" and was nonetheless saved as "AI Hazard Scan: Head
      // Protection — Helmet · HIGH" with 12 hazards — those rows came from an
      // older build's knowledge-bank checklist, but the SAVE PATH that let it
      // into the register is still here and would happily file today's empty
      // failed scan as an AI_SCAN incident with a severity and a PDF.
      //
      // Suppressing the display while leaving the exits open is not a fix: the
      // PDF and the WhatsApp share are generated from `_result`/the incident
      // map, not from what the screen drew, so they re-print exactly what the
      // screen refused to show. An unanalysed photo has no findings to file, so
      // all four exits close together. `_notAnalysedSnack` says why.
      if (!analysed) _notAnalysedBar(sl),

      // ✅ v23: Two-row button layout for proper alignment
      Row(children: [
        Expanded(child: ElevatedButton.icon(
          onPressed: (_result != null && analysed)
              ? (_isSaved ? null : _openReviewSheet)
              : (analysed ? null : _notAnalysedSnack),
          icon: const Icon(Icons.fact_check_outlined,
              size: 14, color: Colors.white),
          label: const Text('Review',
              style: TextStyle(color: Colors.white,
                  fontSize: 11, fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor: analysed ? AppColors.amber : Colors.grey,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10))),
        )),
        const SizedBox(width: 6),
        Expanded(child: ElevatedButton.icon(
          onPressed: !analysed
              ? _notAnalysedSnack
              : (_isSaved ? null : _save),
          icon: Icon(_isSaved ? Icons.check_rounded : Icons.save_outlined,
              size: 14, color: Colors.white),
          label: Text(_isSaved ? 'Saved ✓' : 'Save',
              style: const TextStyle(color: Colors.white,
                  fontSize: 11, fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor:
                (_isSaved || !analysed) ? Colors.grey : AppColors.green,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10))),
        )),
        const SizedBox(width: 6),
        Expanded(child: ElevatedButton.icon(
          onPressed: analysed ? _exportPdf : _notAnalysedSnack,
          icon: const Icon(Icons.picture_as_pdf,
              size: 14, color: Colors.white),
          label: const Text('PDF',
              style: TextStyle(color: Colors.white,
                  fontSize: 11, fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor: analysed ? AppColors.accent : Colors.grey,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10))),
        )),
        const SizedBox(width: 6),
        Expanded(child: ElevatedButton.icon(
          onPressed: analysed ? _shareReport : _notAnalysedSnack,
          icon: const Icon(Icons.share_rounded,
              size: 14, color: Colors.white),
          label: const Text('Share',
              style: TextStyle(color: Colors.white,
                  fontSize: 11, fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor:
                analysed ? const Color(0xFF25D366) : Colors.grey,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10))),
        )),
        const SizedBox(width: 6),
        Expanded(child: OutlinedButton.icon(
          onPressed: _reset,
          icon: Icon(Icons.refresh, size: 14, color: sl.accentText),
          label: Text('New',
              style: TextStyle(color: sl.accentText,
                  fontSize: 11, fontWeight: FontWeight.w700)),
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: AppColors.accent, width: 2),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10))),
        )),
      ]),

      if (_isSaved) ...[
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: ElevatedButton.icon(
          onPressed: _openMitigateSheet,
          icon: const Icon(Icons.engineering_rounded,
              size: 14, color: Colors.white),
          label: const Text('Mitigate Hazards',
              style: TextStyle(color: Colors.white,
                  fontSize: 12, fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.purple,
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10))),
        )),
      ],
    ]);
  }

  // ═══════════════════════════════════════════════════════════════
  //  ★ v35: HAZARD TABLE — 3-column professional layout
  //  Columns: HAZARD OBSERVED | DESCRIPTION | CORRECTIVE ACTION
  //  Severity + Type badge next to hazard name, regulation bold below
  // ═══════════════════════════════════════════════════════════════
  Widget _hazardTable(List hazards, SL sl) {
    // The shared card surface — see the note in `_emptyView`.
    final cardBg = sl.surface;
    final headerBg = sl.isDark ? const Color(0xFF2A2D42) : const Color(0xFFF5F6FA);
    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(color: sl.border.withOpacity(0.4)),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [_cardShadow(sl)]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
        // Title row
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Row(children: [
            Icon(Icons.table_view_outlined, size: 14, color: sl.redText),
            const SizedBox(width: 6),
            Text('HAZARD ANALYSIS', style: TextStyle(
              color: sl.text4, fontSize: SLText.minLabel,
              fontWeight: FontWeight.w700, letterSpacing: 0.9)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(99),
                border: Border.all(color: AppColors.red.withOpacity(0.3))),
              child: Text('${hazards.length} hazards',
                style: TextStyle(color: sl.redText,
                    fontSize: SLText.minBadge, fontWeight: FontWeight.w700))),
          ])),
        // Column headers
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: headerBg,
            border: Border(
              top: BorderSide(color: sl.border.withOpacity(0.3)),
              bottom: BorderSide(color: sl.border.withOpacity(0.3)))),
          child: Row(children: [
            SizedBox(width: 28, child: Text('', style: TextStyle(fontSize: 1))),
            Expanded(flex: 3, child: Text('HAZARD',
              style: TextStyle(color: sl.text4, fontSize: SLText.minLabel,
                fontWeight: FontWeight.w700, letterSpacing: 0.5))),
            Expanded(flex: 4, child: Text('DESCRIPTION',
              style: TextStyle(color: sl.text4, fontSize: SLText.minLabel,
                fontWeight: FontWeight.w700, letterSpacing: 0.5))),
            Expanded(flex: 3, child: Text('ACTION',
              style: TextStyle(color: sl.text4, fontSize: SLText.minLabel,
                fontWeight: FontWeight.w700, letterSpacing: 0.5))),
          ]),
        ),
        // Hazard rows
        ...hazards.asMap().entries.map((entry) {
          final i   = entry.key;
          final h   = entry.value;
          final hm  = Map<String, dynamic>.from(h as Map);
          // A row nobody rated (e.g. one the reviewer added without a
          // severity) reads NOT RATED in grey — never a defaulted MEDIUM.
          final rawSev = _str(hm['severity']);
          final sev = rawSev.isEmpty ? 'NOT RATED' : rawSev;
          final isH = _highlightedRow == i;
          final color = rawSev.isEmpty ? sl.text3 : _sevColor(sev);
          final userAdded = hm['userAdded'] == true;
          final regText = hm['regulation']?.toString() ?? '';
          // Written by HazardValidator. Presence of the reasons list is what
          // distinguishes "scored" from "never checked" — a confidence number
          // alone could have come straight from the model.
          final scored      = hm['confidenceReasons'] is List;
          final conf        = (hm['confidence'] as num?)?.round();
          final needsCheck  = hm['needsReview'] == true;
          final regVerified = hm['regulationVerified'] == true;
          final regBy       = hm['regulationVerifiedBy']?.toString() ?? '';
          final regIssue    = hm['regulationIssue']?.toString() ?? '';
          return Container(
            key: i < _hazardRowKeys.length ? _hazardRowKeys[i] : null,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: isH ? color.withOpacity(0.06) : Colors.transparent,
              border: Border(bottom: BorderSide(
                color: sl.border.withOpacity(0.2), width: 0.5))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // Number badge
              Container(
                width: 22, height: 22,
                margin: const EdgeInsets.only(right: 6, top: 1),
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                child: Center(child: Text('${i+1}',
                  style: const TextStyle(
                    color: Colors.white, fontSize: SLText.minBadge,
                    fontWeight: FontWeight.w900)))),
              // Column 1: HAZARD (name + type/severity + regulation)
              Expanded(flex: 3, child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(hm['name']?.toString() ?? '',
                    style: TextStyle(color: sl.text1, fontSize: 11,
                      fontWeight: FontWeight.w700, height: 1.3)),
                  const SizedBox(height: 4),
                  // Type badge + Severity pill in a row
                  Wrap(spacing: 5, runSpacing: 4, children: [
                    if (userAdded)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          border: Border.all(color: sl.border),
                          borderRadius: BorderRadius.circular(4)),
                        child: Text('Added by you',
                          style: TextStyle(color: sl.text2,
                            fontSize: SLText.minBadge, fontWeight: FontWeight.w700))),
                    if (_str(hm['type']).isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                        decoration: BoxDecoration(
                          color: _typeColor(hm['type'].toString()),
                          borderRadius: BorderRadius.circular(4)),
                        child: Text(hm['type'].toString(),
                          style: TextStyle(
                            color: _typeTextColor(hm['type'].toString()),
                            fontSize: SLText.minBadge, fontWeight: FontWeight.w600))),
                    _sevPill(sev, color),
                  ]),
                  // Regulation — bold, light background, with the outcome of
                  // the citation check attached to it rather than shown
                  // elsewhere: an unverified section number is only meaningful
                  // next to the number itself.
                  if (regText.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(
                          color: sl.isDark
                            ? Colors.white.withOpacity(0.05)
                            : const Color(0xFFF0F4FF),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: scored && !regVerified
                            ? AppColors.amber.withOpacity(0.55)
                            : sl.border.withOpacity(0.3))),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                              if (scored) ...[
                                Padding(
                                  padding: const EdgeInsets.only(top: 1, right: 4),
                                  child: Icon(
                                    regVerified
                                      ? Icons.verified_outlined
                                      : Icons.help_outline,
                                    size: 11,
                                    color: regVerified
                                      ? sl.greenText : sl.amberText)),
                              ],
                              Expanded(child: Text(regText,
                                style: TextStyle(color: sl.text1, fontSize: SLText.minBadge,
                                  fontWeight: FontWeight.w700, height: 1.3))),
                              // ★ 2026-12-22: the cited clause's text, from the
                              // statutory knowledge base.
                              if (hm['regulationRef'] is Map)
                                StatutoryInfoButton(
                                  refs: StatutoryInfoButton.refsOf(hm['regulationRef']),
                                  heading: 'Cited regulation',
                                  subject: hm['name']?.toString() ?? '',
                                  size: 14),
                            ]),
                            if (scored)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  regVerified
                                    ? 'Verified against ${regBy.isEmpty ? "reference" : regBy}'
                                    : (regIssue.isNotEmpty
                                        ? regIssue
                                        : 'Could not be verified — check before issuing'),
                                  style: TextStyle(
                                    color: regVerified ? sl.greenText : sl.amberText,
                                    fontSize: SLText.minBadge, height: 1.3,
                                    fontWeight: FontWeight.w600))),
                          ]),
                      )),
                  // ★ 2026-12-22: legal basis from the statutory knowledge base
                  // (Safety Acts & rules folder) — current law first.
                  // Compact line + "i" (hover / tap) with the full requirement.
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: LegalBasisLine(hazard: hm, fontSize: SLText.minBadge)),
                  // Confidence for THIS hazard, plus the human-check flag.
                  if (scored && conf != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Wrap(spacing: 5, runSpacing: 4, children: [
                        _confidenceChip(conf, hm, sl),
                        if (needsCheck) _needsCheckChip(sl),
                      ])),
                  if (hm['kbCorroboration'] != null &&
                      hm['kbCorroboration'].toString().trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1, right: 3),
                          child: Icon(Icons.menu_book_outlined,
                            size: 10, color: sl.cyanText)),
                        Expanded(child: Text(
                          hm['kbCorroboration'].toString(),
                          style: TextStyle(color: sl.cyanText,
                            fontSize: SLText.minBadge, height: 1.3))),
                      ])),
                  // An unproven claim that something is MISSING. Shown, never
                  // hidden — the rail may genuinely be absent. But it sits at
                  // LOW severity with the reason attached, so a reader is told
                  // to go and look rather than told a conclusion.
                  if (hm['absenceUnconfirmed'] == true)
                    _hazardNote(
                      sl,
                      Icons.visibility_off_outlined,
                      sl.amberText,
                      hm['absenceIssue']?.toString().isNotEmpty == true
                        ? hm['absenceIssue'].toString()
                        : 'Could not confirm this is missing — verify on site.',
                      trailing: hm['severityBeforeAudit'] != null
                        ? ' (model said ${hm['severityBeforeAudit']})'
                        : '',
                    ),
                  // The box was moved onto the person the scan's own per-person
                  // PPE check found without the item (HazardQuality
                  // .auditPersonAttribution). Said so the move is not silent.
                  if (hm['attributionNote']?.toString().isNotEmpty == true)
                    _hazardNote(
                      sl,
                      Icons.person_search_outlined,
                      sl.amberText,
                      hm['attributionNote'].toString(),
                    ),
                  // The model marked an area so large it located nothing, so no
                  // box was drawn for this row. Said out loud, because a reader
                  // comparing rows to boxes would otherwise assume one was lost.
                  if (hm['locationUnpinned'] == true)
                    _hazardNote(
                      sl,
                      Icons.crop_free_rounded,
                      sl.amberText,
                      hm['locationIssue']?.toString().isNotEmpty == true
                        ? hm['locationIssue'].toString()
                        : 'The marked area covered most of the photograph, so no '
                          'box was drawn — identify the location on site.',
                    ),
                  // A figure one photograph cannot establish. Flagged because
                  // this is the number that gets copied into an incident file.
                  if (hm['unmeasuredFigure'] != null)
                    _hazardNote(
                      sl,
                      Icons.straighten_outlined,
                      sl.amberText,
                      '"${hm['unmeasuredFigure']}" is not measurable from a '
                      'photograph — measure on site before quoting it.',
                    ),
                  // Says out loud that the model reported this more than once,
                  // so a reader who remembers three rows knows where they went.
                  if (hm['mergedFrom'] is List &&
                      (hm['mergedFrom'] as List).length > 1)
                    _hazardNote(
                      sl,
                      Icons.merge_type_rounded,
                      sl.text3,
                      'Reported ${(hm['mergedFrom'] as List).length} ways, '
                      'merged: ${(hm['mergedFrom'] as List).join(' • ')}',
                    ),
                ],
              )),
              const SizedBox(width: 8),
              // Column 2: DESCRIPTION
              Expanded(flex: 4, child: Text(
                hm['description']?.toString() ?? '',
                style: TextStyle(color: sl.text2, fontSize: SLText.minLabel, height: 1.4))),
              const SizedBox(width: 8),
              // Column 3: CORRECTIVE ACTION
              Expanded(flex: 3, child: Text(
                hm['correctiveAction']?.toString() ?? '',
                style: TextStyle(color: sl.text1, fontSize: SLText.minLabel,
                  fontWeight: FontWeight.w500, height: 1.4))),
            ]),
          );
        }),
      ]));
  }

  // ═══════════════════════════════════════════════════════════════
  //  CONFIDENCE & VALIDATION  (HazardValidator output)
  // ═══════════════════════════════════════════════════════════════

  /// Report-level roll-up: how many citations stood up to checking and how many
  /// findings want a human eye. Shown beside the overall risk so the reader
  /// knows how much of the report is corroborated before reading any of it.
  Widget _validationStrip(Map<String, dynamic> v, SL sl) {
    final total    = (v['hazards'] as num?)?.round() ?? 0;
    final verified = (v['citationsVerified'] as num?)?.round() ?? 0;
    final review   = (v['needsReview'] as num?)?.round() ?? 0;
    if (total == 0) return const SizedBox.shrink();
    final mean = (v['meanConfidence'] as num?)?.round();
    // This strip is how much of the report is corroborated — the one figure that
    // qualifies everything above it. At 9px, unboxed, and pressed against the
    // risk headline it read as a rendering artefact. It now sits in its own
    // ruled band at the shared label size, with dot separators so three
    // independent facts do not run together into one sentence.
    Widget item(String s, Color c, {bool strong = true}) => Text(s,
        style: TextStyle(
            color: c,
            fontSize: SLText.minLabel,
            height: 1.3,
            fontWeight: strong ? FontWeight.w600 : FontWeight.w400));
    final dot = Text('·',
        style: TextStyle(color: sl.text4, fontSize: SLText.minLabel));
    final parts = <Widget>[
      item('$verified/$total citations verified',
          verified == total ? sl.greenText : sl.amberText),
      if (review > 0) item('$review need a check', sl.amberText),
      if (mean != null) item('avg $mean% per hazard', sl.text3, strong: false),
    ];
    final children = <Widget>[];
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) children.add(dot);
      children.add(parts[i]);
    }
    return Container(
      margin: const EdgeInsets.only(top: SLSpace.md),
      padding: const EdgeInsets.symmetric(
          horizontal: SLSpace.md, vertical: SLSpace.sm),
      decoration: BoxDecoration(
        color: sl.card2,
        borderRadius: BorderRadius.circular(SLRadius.sm),
        border: Border.all(color: sl.border),
      ),
      child: Wrap(
          spacing: SLSpace.sm,
          runSpacing: SLSpace.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: children),
    );
  }

  /// Colour band for a per-hazard confidence figure. Fill tokens only — every
  /// caller pairs these with `sl.textOn(...)` or a `*Text` variant.
  Color _confColor(int c) {
    if (c >= 80) return AppColors.green;
    if (c >= 60) return AppColors.cyan;
    if (c >= 40) return AppColors.amber;
    return AppColors.red;
  }

  /// Tappable per-hazard confidence pill. Tapping opens the itemised reasons:
  /// a bare number a safety officer cannot interrogate would invite either
  /// blind trust or blanket dismissal.
  Widget _confidenceChip(int conf, Map<String, dynamic> hm, SL sl) {
    final c = _confColor(conf);
    return GestureDetector(
      onTap: () => _showConfidenceDetail(hm, conf),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: c.withOpacity(0.12),
          border: Border.all(color: c, width: 1),
          borderRadius: BorderRadius.circular(4)),
        child: Row(children: [
          Icon(Icons.insights_outlined, size: 12, color: sl.textOn(c)),
          const SizedBox(width: 3),
          Text('$conf% confident',
            style: TextStyle(color: sl.textOn(c),
              fontSize: SLText.minBadge, fontWeight: FontWeight.w800)),
          const SizedBox(width: 2),
          Icon(Icons.info_outline, size: 12, color: sl.textOn(c)),
        ])));
  }

  /// One small annotation line under a hazard: icon + wrapping text.
  ///
  /// Shared so the absence flag, the unmeasurable-figure flag and the merge note
  /// cannot drift apart visually — three different-looking warnings under one
  /// row read as three unrelated problems.
  ///
  /// Set at 10.5px, not the 9px used by the knowledge-base citation above it.
  /// That note is supporting evidence; these three each ask the reader to go and
  /// check something on site, so they must survive a phone screen in daylight.
  Widget _hazardNote(SL sl, IconData icon, Color colour, String text,
          {String trailing = ''}) =>
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 1.5, right: 3),
            child: Icon(icon, size: 11, color: colour)),
          Expanded(child: Text('$text$trailing',
            style: TextStyle(color: colour, fontSize: SLText.minLabel, height: 1.3,
              fontWeight: FontWeight.w600))),
        ]));

  Widget _needsCheckChip(SL sl) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: AppColors.amber.withOpacity(0.14),
      border: Border.all(color: AppColors.amber, width: 1),
      borderRadius: BorderRadius.circular(4)),
    child: Row(children: [
      Icon(Icons.person_search_outlined, size: 12,
        color: sl.textOn(AppColors.amber)),
      const SizedBox(width: 3),
      Text('CHECK ON SITE',
        style: TextStyle(color: sl.textOn(AppColors.amber),
          fontSize: SLText.minBadge, fontWeight: FontWeight.w800)),
    ]));

  /// Explains one hazard's score, item by item, in the validator's own words.
  void _showConfidenceDetail(Map<String, dynamic> hm, int conf) {
    final sl = SL.of(context);
    final reasons = (hm['confidenceReasons'] as List?) ?? const [];
    final basis = hm['confidenceBasis']?.toString() ?? '';
    final modelConf = (hm['modelConfidence'] as num?)?.round();
    final c = _confColor(conf);
    showModalBottomSheet(
      context: context,
      backgroundColor: sl.isDark ? const Color(0xFF252840) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: c.withOpacity(0.14),
                      border: Border.all(color: c),
                      borderRadius: BorderRadius.circular(6)),
                    child: Text('$conf%',
                      style: TextStyle(color: sl.textOn(c),
                        fontSize: 13, fontWeight: FontWeight.w900))),
                  const SizedBox(width: 10),
                  Expanded(child: Text('How this confidence was worked out',
                    style: TextStyle(color: sl.text1,
                      fontSize: 12.5, fontWeight: FontWeight.w800))),
                ]),
                const SizedBox(height: 6),
                Text(
                  hm['name']?.toString() ?? '',
                  style: TextStyle(color: sl.text2, fontSize: 11,
                    fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                Text(
                  basis == 'model'
                    ? 'Started from the AI\'s own score for this hazard'
                        '${modelConf != null ? " ($modelConf%)" : ""}, then '
                        'adjusted by what the app could check independently.'
                    : basis == 'report'
                      ? 'The AI gave no score for this hazard, so the '
                        'report-level figure was used as a starting point and '
                        'then adjusted by what the app could check.'
                      : 'The AI gave no confidence score, so a neutral '
                        'starting point was used and then adjusted by what the '
                        'app could check.',
                  style: TextStyle(color: sl.text3, fontSize: SLText.minLabel, height: 1.45)),
                const SizedBox(height: 12),
                ...reasons.whereType<Map>().map((r) {
                  final delta = (r['delta'] as num?)?.round() ?? 0;
                  final severe = r['severe'] == true;
                  final tone = delta > 0
                    ? AppColors.green
                    : (severe || delta <= -15 ? AppColors.red : AppColors.amber);
                  final toneText = delta > 0
                    ? sl.greenText
                    : (severe || delta <= -15 ? sl.redText : sl.amberText);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 7),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                      Container(
                        width: 40,
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        decoration: BoxDecoration(
                          color: delta == 0
                            ? sl.border.withOpacity(0.25)
                            : tone.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(4)),
                        child: Center(child: Text(
                          delta == 0
                            ? '—'
                            : (delta > 0 ? '+$delta' : '$delta'),
                          style: TextStyle(
                            color: delta == 0 ? sl.text3 : toneText,
                            fontSize: SLText.minLabel, fontWeight: FontWeight.w800)))),
                      const SizedBox(width: 9),
                      Expanded(child: Text(r['label']?.toString() ?? '',
                        style: TextStyle(
                          color: severe ? sl.text1 : sl.text2,
                          fontSize: SLText.minLabel, height: 1.4,
                          fontWeight: severe
                            ? FontWeight.w700 : FontWeight.w400))),
                    ]));
                }),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: sl.isDark
                      ? Colors.white.withOpacity(0.04)
                      : const Color(0xFFF5F6FA),
                    borderRadius: BorderRadius.circular(8)),
                  child: Text(
                    'A low score does not mean the hazard is not real — it '
                    'means the app could not corroborate it, so it is worth '
                    'confirming on site. Nothing is hidden from this report.',
                    style: TextStyle(color: sl.text3,
                      fontSize: SLText.minBadge, height: 1.45))),
              ])))));
  }

  Widget _sevPill(String sev, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color.withOpacity(0.12),
      border: Border.all(color: color, width: 1),
      borderRadius: BorderRadius.circular(4)),
    child: Text(sev,
      style: TextStyle(color: SL.of(context).textOn(color), fontSize: SLText.minBadge,
          fontWeight: FontWeight.w800)));

  Color _sevColor(String sev) {
    switch (sev.toUpperCase()) {
      case 'CRITICAL': return AppColors.crit;
      case 'HIGH':     return AppColors.red;
      case 'MEDIUM':   return AppColors.cyan;
      case 'LOW':      return AppColors.green;
      default:         return AppColors.amber;
    }
  }

  /// Background color for hazard type badge
  Color _typeColor(String type) {
    switch (type.toLowerCase()) {
      case 'line of fire': return const Color(0xFFFFE0E0); // soft red
      case 'unsafe act':   return const Color(0xFFFFF3E0); // soft orange
      case 'unsafe condition': return const Color(0xFFE3F2FD); // soft blue
      default: return const Color(0xFFF3E5F5); // soft purple
    }
  }

  /// Text color for hazard type badge
  Color _typeTextColor(String type) {
    switch (type.toLowerCase()) {
      case 'line of fire': return const Color(0xFFC62828); // dark red
      case 'unsafe act':   return const Color(0xFFE65100); // dark orange
      case 'unsafe condition': return const Color(0xFF1565C0); // dark blue
      default: return const Color(0xFF6A1B9A); // dark purple
    }
  }

  /// Width that per-chip caps inside the results column should be measured
  /// against: the window on a phone, the content cap on anything wider.
  ///
  /// Anything in this tab sizing itself as a fraction of
  /// `MediaQuery.size.width` is measuring the wrong box — the body is wrapped
  /// in [ContentWidth] at [SLLayout.content], so past that point the window
  /// keeps growing and the column does not.
  double _chipBasis(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    return w > SLLayout.content ? SLLayout.content : w;
  }

  // ✅ NEW: Hazard Map Legend — horizontally scrollable numbered chips
  // that correlate to bounding boxes on the image. Tapping a chip
  // triggers _onBboxTap which highlights the matching table row.
  Widget _hazardLegendStrip(List hazards, SL sl) {
    // The shared card surface — see the note in `_emptyView`.
    final cardBg = sl.surface;
    return Container(
      // Same padding, radius, border and shadow as every other card in the
      // results column. This one was 10/8/10/10 at radius 10 with a 0.35 border
      // and no shadow, sitting directly above a card at padding 12, radius 12,
      // border 0.4 and a shadow — three cards in one vertical stack, no two of
      // them alike. Adjacent cards differing by two pixels of radius does not
      // read as variety; it reads as unfinished.
      padding: const EdgeInsets.all(SLSpace.md),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(SLRadius.md),
        border: Border.all(color: sl.border.withOpacity(0.4)),
        boxShadow: [_cardShadow(sl)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
        Row(children: [
          const Icon(Icons.my_location_rounded,
              size: 12, color: AppColors.accent),
          const SizedBox(width: 5),
          // Matches the SUMMARY eyebrow: same level in the hierarchy, same size.
          // Also shortened — "TAP A CHIP OR BOX TO LOCATE" is an instruction that
          // belongs on the thing being tapped, not in the section label, and at
          // 12px the old wording no longer fits a phone width.
          Expanded(child: Text('HAZARD MAP',
            style: TextStyle(color: sl.text4, fontSize: SLText.minLabel,
                fontWeight: FontWeight.w700, letterSpacing: 0.9))),
          Text('Tap to locate',
            style: TextStyle(color: sl.text4, fontSize: SLText.minBadge)),
        ]),
        const SizedBox(height: SLSpace.sm),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: hazards.asMap().entries.map((e) {
              final i     = e.key;
              final h     = Map<String, dynamic>.from(e.value as Map);
              final sev   = (h['severity'] ?? 'MEDIUM').toString();
              final color = _sevColor(sev);
              final name  = h['name']?.toString() ?? 'Hazard';
              final isHighlighted = _highlightedRow == i;
              return GestureDetector(
                onTap: () => _onBboxTap(i),
                child: Container(
                  margin: const EdgeInsets.only(right: SLSpace.sm),
                  padding: const EdgeInsets.fromLTRB(
                      SLSpace.xs, SLSpace.xs, SLSpace.sm, SLSpace.xs),
                  decoration: BoxDecoration(
                    color: isHighlighted
                        ? color.withOpacity(0.18)
                        : color.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(SLRadius.sm),
                    border: Border.all(
                        color: color,
                        width: isHighlighted ? 1.5 : 1),
                  ),
                  child: Row(children: [
                    Container(
                      width: 22, height: 22,
                      decoration: BoxDecoration(
                          color: color, shape: BoxShape.circle),
                      child: Center(child: Text('${i+1}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: SLText.minBadge,
                          fontWeight: FontWeight.w800))),
                    ),
                    const SizedBox(width: SLSpace.sm),
                    // 150px was a phone-era guess applied at every window size,
                    // so "Suspended load over process area" truncated to
                    // "Suspended load over proc…" on a 1900px desktop with the
                    // rest of the row empty. Scale the cap with the viewport and
                    // keep the old value as the phone floor.
                    // Scaled off the CONTENT column, not the window: the tab's
                    // body is capped at SLLayout.content, so a raw window
                    // fraction kept growing after the column had stopped and
                    // this chip claimed a third of a 1920px browser inside a
                    // 720px card.
                    ConstrainedBox(
                      constraints: BoxConstraints(
                          maxWidth: (_chipBasis(context) * 0.32)
                              .clamp(150.0, 300.0)),
                      child: Text(
                        name,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(
                            color: sl.text1, fontSize: SLText.minBadge,
                            fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: SLSpace.sm),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                          color: color.withOpacity(0.18),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: color)),
                      child: Text(
                        sev.substring(0, sev.length > 4 ? 4 : sev.length),
                        style: TextStyle(
                            color: sl.textOn(color),
                            fontSize: SLText.minBadge,
                            fontWeight: FontWeight.w800)),
                    ),
                  ]),
                ),
              );
            }).toList(),
          ),
        ),
        // The red mark needs explaining, or it reads as decoration. What it says
        // depends on WHICH mark was drawn — see the note on _lofPick.
        if (_lofPick(hazards) != null) ...[
          const SizedBox(height: 7),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 1, right: 5),
              child: Icon(
                  _lofPick(hazards)!.lof.personVisible
                      ? Icons.arrow_outward_rounded
                      : Icons.crop_free_rounded,
                  size: 12, color: sl.redText)),
            Expanded(child: Text(
              _lofPick(hazards)!.lof.personVisible
                ? 'Red arrow = LINE OF FIRE: energy source → the person in its '
                  'path.'
                : 'Dashed red box = DANGER ZONE: where this energy would strike. '
                  'No person is visible in this photo, so no arrow is drawn and '
                  'nobody is being reported as exposed.',
              style: TextStyle(color: sl.redText, fontSize: SLText.minBadge, height: 1.35,
                  fontWeight: FontWeight.w600))),
          ]),
        ],
      ]));
  }

  /// The one line of fire the painter will draw, or null if it will draw none.
  ///
  /// This used to be a COUNT, and the legend read "1 person exposed" off it. That
  /// was wrong twice over: the image now carries exactly one path however many
  /// hazards have one, and a path is not a person — a scan of an empty gantry with
  /// nobody in the frame still produces a path, which is drawn as a danger zone.
  /// Reading the count as people put "1 person exposed" under a photograph with
  /// no one in it. Ask the same helper the painter asks, and describe what it
  /// actually returned.
  ({int index, LineOfFire lof})? _lofPick(List hazards) {
    // EXACTLY what HazardAnnotatedImage draws (collect: live paths only,
    // standalone zones included), so this note never explains a mark that
    // is not on the photo.
    final all = LineOfFireGeometry.collect(hazards,
        check: _result?[LineOfFireGeometry.kCheckKey], max: 1);
    return all.isEmpty ? null : all.first;
  }

  Widget _infoBox(SL sl) {
    // The shared card surface — see the note in `_emptyView`.
    final cardBg = sl.surface;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cardBg,
        border: Border.all(color: AppColors.accent.withOpacity(0.35)),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [_cardShadow(sl)]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
        Row(children: [
          const Icon(Icons.info_outline_rounded,
              size: 14, color: AppColors.accent),
          const SizedBox(width: 6),
          Text('How AI Hazard Scan works',
            style: TextStyle(color: sl.text1, fontSize: 12,
                fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 8),
        _infoRow('1.', 'Capture: take a workplace photo', sl),
        _infoRow('2.', 'AI Scan: Gemini detects all hazards', sl),
        _infoRow('3.', 'Review: see all hazards & regulations', sl),
        _infoRow('4.', 'Save: stores to device + server', sl),
        _infoRow('5.', 'Mitigate: add action per hazard & close', sl),
      ]));
  }

  Widget _infoRow(String icon, String text, SL sl) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Row(children: [
      Text(icon, style: const TextStyle(fontSize: 12)),
      const SizedBox(width: 8),
      Expanded(child: Text(text, style: TextStyle(
          color: sl.text2, fontSize: 11, height: 1.4))),
    ]));

  // ── GPS Location Card ──────────────────────────────────────
  Widget _locationCard(SL sl) {
    if (_capturedLocation == null || !_capturedLocation!.isValid) {
      return const SizedBox.shrink();
    }

    final loc = _capturedLocation!;
    return Container(
      margin: const EdgeInsets.fromLTRB(0, 0, 0, 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: sl.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.accent.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.location_on, color: sl.accentText, size: 18),
              const SizedBox(width: 8),
              Text('GPS Location', style: TextStyle(
                color: sl.text1,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              )),
              const Spacer(),
              // Edit button
              GestureDetector(
                onTap: _editLocation,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.accent.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.edit, size: 14, color: sl.accentText),
                      const SizedBox(width: 4),
                      Text('Edit', style: TextStyle(
                        color: sl.accentText,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      )),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // GPS Coordinates
          if (loc.latitude != null && loc.longitude != null) ...[
            _locationRow(Icons.gps_fixed,
              '${loc.latitude!.toStringAsFixed(6)}, ${loc.longitude!.toStringAsFixed(6)}', sl),
            if (loc.accuracy != null)
              _locationRow(Icons.my_location,
                'Accuracy: ±${loc.accuracy!.toStringAsFixed(1)}m', sl),
          ],

          // Address
          if (loc.address != null && loc.address!.isNotEmpty) ...[
            const SizedBox(height: 4),
            _locationRow(Icons.place, loc.address!, sl),
          ],

          // Timestamp
          const SizedBox(height: 4),
          _locationRow(Icons.access_time,
            'Captured: ${_formatLocationTimestamp(loc.timestamp)}', sl),

          // Google Maps link
          if (loc.latitude != null && loc.longitude != null) ...[
            const SizedBox(height: 8),
            GestureDetector(
              onTap: () => _openInMaps(loc.latitude!, loc.longitude!),
              child: Row(
                children: [
                  Icon(Icons.map, size: 14, color: sl.accentText),
                  const SizedBox(width: 6),
                  Text('View on Google Maps',
                    style: TextStyle(color: sl.accentText, fontSize: 12)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _locationRow(IconData icon, String text, SL sl) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 14, color: sl.text3),
          const SizedBox(width: 8),
          Expanded(child: Text(text,
            style: TextStyle(color: sl.text2, fontSize: 11.5))),
        ],
      ),
    );
  }

  String _formatLocationTimestamp(DateTime dt) {
    return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  void _editLocation() {
    final latCtrl = TextEditingController(
      text: _capturedLocation?.latitude?.toString() ?? '',
    );
    final lonCtrl = TextEditingController(
      text: _capturedLocation?.longitude?.toString() ?? '',
    );
    final addrCtrl = TextEditingController(
      text: _capturedLocation?.address ?? '',
    );

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit Location'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: latCtrl,
              decoration: const InputDecoration(
                labelText: 'Latitude',
                hintText: 'e.g., 23.456789',
              ),
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: lonCtrl,
              decoration: const InputDecoration(
                labelText: 'Longitude',
                hintText: 'e.g., 78.123456',
              ),
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: addrCtrl,
              decoration: const InputDecoration(
                labelText: 'Address (optional)',
              ),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              final lat = double.tryParse(latCtrl.text);
              final lon = double.tryParse(lonCtrl.text);
              if (lat != null && lon != null) {
                setState(() {
                  _capturedLocation = LocationData(
                    latitude: lat,
                    longitude: lon,
                    address: addrCtrl.text.isEmpty ? null : addrCtrl.text,
                    accuracy: _capturedLocation?.accuracy,
                    timestamp: _capturedLocation?.timestamp ?? DateTime.now(),
                  );
                  _locationController.text = GeoService.getDisplayAddress(_capturedLocation!);
                });
                _snack('✅ Location updated', AppColors.green);
              } else {
                _snack('⚠️ Invalid coordinates', AppColors.red);
              }
              Navigator.pop(ctx);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void _openInMaps(double lat, double lon) async {
    final url = Uri.parse(GeoService.getGoogleMapsUrl(lat, lon));
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    }
  }
}

