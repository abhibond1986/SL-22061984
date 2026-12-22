import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:safety_lens/screens/spi_dashboard.dart';
import 'package:safety_lens/screens/admin/spi_panel.dart';
import 'package:safety_lens/services/spi_analytics.dart';

Future<void> _font(String family, List<String> files) async {
  final l = FontLoader(family);
  for (final f in files) { l.addFont(Future.value(ByteData.view(File(f).readAsBytesSync().buffer))); }
  await l.load();
}

SpiInput e(String plant, String dept, String month, {int rep = 2, int other = 2, int fatal = 0,
    double audit = 85, int ev = 1, double hod = 85, int lofNone = 1, int ppe = 36, int reports = 60, bool bad = false}) =>
  SpiInput.fromJson({...SpiInput.aCobExample.toJson(), 'plant': plant, 'department': dept, 'month': month,
    'reportableContract': rep, 'otherLtiContract': other, 'fatalContract': fatal, 'auditPct': audit,
    'minorEvents': ev, 'mamrHodPct': hod, 'lofNone': lofNone, 'ppeCompliant': ppe, 'verifiedReports': reports,
    if (bad) 'actionsClosedOnTime': 45, if (bad) 'lofUnguardedHighRisk': true, if (bad) 'lofNone': 0});

void main() {
  final root = '/tmp/fl/flutter/bin/cache/artifacts/material_fonts';
  const bsp = 'BSP — Bhilai Steel Plant', bsl = 'BSL — Bokaro Steel Plant', rsp = 'RSP — Rourkela Steel Plant',
      dsp = 'DSP — Durgapur Steel Plant', asp = 'ASP — Alloy Steels Plant', ssp = 'SSP — Salem Steel Plant';
  final entries = <SpiInput>[];
  final ms = ['2026-08', '2026-09', '2026-10', '2026-11'];
  for (var i = 0; i < ms.length; i++) {
    final m = ms[i];
    entries.addAll([
      e(bsp, 'SMS-2', m, rep: 3 - (i ~/ 2), audit: 80 + i * 3.0),
      e(bsp, 'Blast Furnace', m, rep: 1, other: 1, audit: 92),
      e(bsp, 'Coke Ovens', m, rep: 5, other: 5, hod: 70, lofNone: 4, reports: 30),
      e(bsl, 'Coke Ovens', m, rep: 4, audit: 75, ppe: 30),
      e(bsl, 'Hot Strip Mill', m, rep: 1, other: 0, ev: 0, audit: 90),
      e(rsp, 'Blast Furnace', m, fatal: i >= 2 ? 1 : 0, rep: 2),
      e(rsp, 'Plate Mill', m, rep: 0, other: 1, audit: 95, ev: 0, bad: m == '2026-11'),
      e(dsp, 'SMS', m, rep: 2, other: 3, audit: 70 + i * 2.0),
      e(asp, 'SMS', m, rep: 0, other: 1, audit: 88, ev: 0),
      e(ssp, 'Cold Rolling Mill', m, rep: 0, other: 0, audit: 93, ev: 0, ppe: 40, reports: 80),
    ]);
  }
  Future<void> shoot(WidgetTester t, Size size, String name, Widget w) async {
    await t.runAsync(() async {
      await _font('Roboto', ['$root/Roboto-Regular.ttf', '$root/Roboto-Medium.ttf', '$root/Roboto-Bold.ttf', '$root/Roboto-Black.ttf']);
      await _font('MaterialIcons', ['$root/MaterialIcons-Regular.otf']);
    });
    t.view.physicalSize = size; t.view.devicePixelRatio = 1.0;
    final key = GlobalKey();
    await t.runAsync(() async {
      await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        home: Scaffold(body: w))));
      for (var i = 0; i < 6; i++) { await Future.delayed(const Duration(milliseconds: 150)); await t.pump(const Duration(milliseconds: 100)); }
      final ro = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final im = await ro.toImage(pixelRatio: 1.0);
      final bd = await im.toByteData(format: ui.ImageByteFormat.png);
      File('/tmp/out/$name.png')..createSync(recursive: true)..writeAsBytesSync(bd!.buffer.asUint8List());
    });
    await t.pumpWidget(const SizedBox());
  }
  setUp(() => SharedPreferences.setMockInitialValues({}));
  testWidgets('dashboard', (t) async {
    await shoot(t, const Size(1240, 2400), 'spi_dashboard', SpiDashboard(entries: entries));
  });
  testWidgets('entry with errors', (t) async {
    await shoot(t, const Size(1180, 1500), 'spi_entry_check', const SpiPanel(actor: 'abhin'));
  });
}
