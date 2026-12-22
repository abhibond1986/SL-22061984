// lib/widgets/mamr_profile_card.dart
//
// ★ 2026-12-22 (owner request): the user's MAMR details on their profile.
//
// WHAT IT SHOWS. Once the admin has uploaded the MAMR list for the person's
// plant/unit (the rule in MamrVisibility), a "MAMR — My Area My
// Responsibility" card with:
//   * the plant's list: how many active areas, when it was last uploaded;
//   * every area that names this person as responsible, with its department
//     and anyone they share it with;
//   * or, when the list does not name them, a plain "not named yet" line;
//   * for an SED, which plants' lists they manage.
//
// BEFORE the list is uploaded the card renders NOTHING — MAMR is not visible
// to the user anywhere until then.
//
// DERIVED, NOT STORED. Nothing is written onto the user record: the register
// is the truth (same reasoning as MamrDeclaration), so the card updates by
// itself on MamrService.revision — the moment a new upload syncs — and an
// area that is reassigned simply disappears from it. It also avoids adding a
// column to app_users, which SupabaseService.upsertUser cannot tolerate on an
// un-migrated project (see mamr_service.dart header).
//
// Used by MyProfileScreen (own profile) and EmployeeProfileScreen (admin's
// view of any employee), so both read the same rule.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../main.dart';
import '../services/assignment_inbox.dart';
import '../services/i18n.dart';
import '../services/mamr_service.dart';

class MamrProfileCard extends StatefulWidget {
  final Map<String, dynamic>? user;

  /// Text for the "you" form. The admin's view of another employee passes
  /// false, which keeps the same facts in third-person wording.
  final bool isSelf;

  const MamrProfileCard({super.key, required this.user, this.isSelf = true});

  @override
  State<MamrProfileCard> createState() => _MamrProfileCardState();
}

class _View {
  final bool visible;
  final String plantLabel;
  final MamrRegister? register;
  final List<MamrDeclaration> mine;
  final List<String> sedPlants;
  const _View({
    required this.visible,
    this.plantLabel = '',
    this.register,
    this.mine = const [],
    this.sedPlants = const [],
  });
  static const hidden = _View(visible: false);
}

class _MamrProfileCardState extends State<MamrProfileCard> {
  _View _v = _View.hidden;

  @override
  void initState() {
    super.initState();
    MamrService.revision.addListener(_load);
    _load();
  }

  @override
  void didUpdateWidget(MamrProfileCard old) {
    super.didUpdateWidget(old);
    if (old.user != widget.user) _load();
  }

  @override
  void dispose() {
    MamrService.revision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final u = widget.user;
    _View v;
    try {
      if (!await MamrService.isVisibleFor(u)) {
        v = _View.hidden;
      } else {
        final own = await MamrService.userPlantCode(u);
        final reg = own.isEmpty ? null : await MamrService.getRegister(own);
        v = _View(
          visible: true,
          plantLabel: own.isEmpty ? '' : await MamrService.plantLabelFor(own),
          register: (reg == null || reg.isEmpty) ? null : reg,
          mine: await MamrService.declarationsFor(u),
          sedPlants: await MamrService.sedPlantsOf(u),
        );
      }
    } catch (_) {
      v = _View.hidden;
    }
    if (mounted) setState(() => _v = v);
  }

  static String _date(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? '-' : DateFormat('d MMM yyyy').format(d.toLocal());
  }

  @override
  Widget build(BuildContext context) {
    if (!_v.visible) return const SizedBox.shrink();
    final sl = SL.of(context);
    final reg = _v.register;
    // The same identity set MamrObs.ownsArea / declarationsFor match on, so
    // "is this me" cannot disagree with the list of areas above it.
    final ids = widget.user == null
        ? const <String>{}
        : AssignmentInbox.identities(widget.user!);
    final myMobile = normaliseMobile(widget.user?['mobile']?.toString());

    bool isMe(MamrPerson p) =>
        (p.username.isNotEmpty && ids.contains(p.username)) ||
        (myMobile.isNotEmpty && p.mobile == myMobile);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: sl.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: sl.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.place_rounded, size: 18, color: sl.accentText),
          const SizedBox(width: 8),
          Expanded(
            child: Text(I18n.t('profile.mamr'),
                style: TextStyle(
                    color: sl.text1,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 10),
        if (reg != null)
          Text(
              I18n.t('profile.mamrList', args: {
                'plant': _v.plantLabel.isEmpty ? reg.plant : _v.plantLabel,
                'n': '${reg.activeAreas.length}',
                'date': _date(reg.updatedAt),
              }),
              style: TextStyle(color: sl.text3, fontSize: 12.5, height: 1.35)),
        if (reg != null) const SizedBox(height: 10),
        if (_v.mine.isEmpty)
          Text(
              widget.isSelf
                  ? I18n.t('profile.mamrNone')
                  : 'Not named as MAMR for any area in the uploaded list.',
              style: TextStyle(color: sl.text2, fontSize: 13, height: 1.4))
        else ...[
          Text(widget.isSelf ? I18n.t('profile.mamrYours') : 'MAMR for',
              style: TextStyle(
                  color: sl.text3, fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          for (final d in _v.mine) _areaTile(sl, d, isMe),
        ],
        if (_v.sedPlants.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(children: [
            Icon(Icons.admin_panel_settings_outlined,
                size: 16, color: sl.accentText),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  widget.isSelf
                      ? I18n.t('profile.mamrSed',
                          args: {'plants': _v.sedPlants.join(', ')})
                      : 'SED (list manager): ${_v.sedPlants.join(', ')}',
                  style: TextStyle(
                      color: sl.text2, fontSize: 12.5, height: 1.35)),
            ),
          ]),
        ],
        const SizedBox(height: 10),
        Text(I18n.t('profile.mamrAuto'),
            style: TextStyle(color: sl.text4, fontSize: 11.5, height: 1.35)),
      ]),
    );
  }

  Widget _areaTile(
      SL sl, MamrDeclaration d, bool Function(MamrPerson) isMe) {
    final others = d.area.persons.where((p) => !isMe(p)).toList();
    final multiPlant = _v.mine.map((m) => m.plant).toSet().length > 1;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: sl.card2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: sl.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(d.area.area,
            style: TextStyle(
                color: sl.text1, fontSize: 14, fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(
            [
              if (multiPlant) d.plant,
              if (d.area.dept.isNotEmpty) d.area.dept,
              'SN ${d.area.sn}',
            ].join(' · '),
            style: TextStyle(color: sl.text3, fontSize: 12.5)),
        if (others.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
              '${I18n.t('profile.mamrWith')}: '
              '${others.map((p) => p.designation.isEmpty ? p.name : '${p.name} (${p.designation})').join(', ')}',
              style: TextStyle(color: sl.text2, fontSize: 12.5, height: 1.35)),
        ],
      ]),
    );
  }
}
