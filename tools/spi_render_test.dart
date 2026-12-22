// Render check for Admin → SPI v5 (Testing). Run from a project copy:
//   OUT=/tmp/out flutter test test/spi_render_test.dart
// The Risk-category dropdown shows black boxes in this harness only: an explicit
// DropdownButtonFormField style has no fontFamily, so flutter_test falls back to Ahem.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:safety_lens/screens/admin/spi_panel.dart';
import 'package:safety_lens/services/local_db.dart';
import 'package:safety_lens/services/spi_core.dart';
import 'package:safety_lens/services/mamr_core.dart';
import 'package:safety_lens/widgets/mamr_profile_card.dart';
import 'package:safety_lens/widgets/statutory_info.dart';
import 'package:safety_lens/services/statutory_kb.dart';

Future<void> _font(String family, List<String> files) async {
  final l = FontLoader(family);
  for (final f in files) {
    final b = File(f).readAsBytesSync();
    l.addFont(Future.value(ByteData.view(b.buffer)));
  }
  await l.load();
}

void main() {
  final root = '/tmp/fl/flutter/bin/cache/artifacts/material_fonts';
  final out = Platform.environment['OUT'] ?? '/tmp/out';

  Future<void> shoot(WidgetTester t, Size size, String name, Widget home,
      {bool dark = false, Future<void> Function()? act}) async {
    await t.runAsync(() async {
      await _font('Roboto', ['$root/Roboto-Regular.ttf', '$root/Roboto-Medium.ttf',
        '$root/Roboto-Bold.ttf', '$root/Roboto-Black.ttf']);
      await _font('MaterialIcons', ['$root/MaterialIcons-Regular.otf']);
    });
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1.0;
    final key = GlobalKey();
    await t.runAsync(() async {
      await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true,
            brightness: dark ? Brightness.dark : Brightness.light),
        home: Scaffold(body: home),
      )));
      for (var i = 0; i < 6; i++) {
        await Future.delayed(const Duration(milliseconds: 150));
        await t.pump(const Duration(milliseconds: 100));
      }
      if (act != null) await act();
      for (var i = 0; i < 6; i++) {
        await Future.delayed(const Duration(milliseconds: 150));
        await t.pump(const Duration(milliseconds: 100));
      }
      final ro = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final im = await ro.toImage(pixelRatio: 1.0);
      final bd = await im.toByteData(format: ui.ImageByteFormat.png);
      Directory(out).createSync(recursive: true);
      File('$out/$name.png').writeAsBytesSync(bd!.buffer.asUint8List());
    });
    await t.pumpWidget(const SizedBox());
  }

  SpiInput dept(String plant, String d, double reg, double con, int rep, int ev, double audit) =>
      SpiInput.fromJson({...SpiInput.aCobExample.toJson(), 'plant': plant, 'department': d,
        'regularManHours': reg, 'contractManHours': con, 'reportableContract': rep,
        'otherLtiContract': 0, 'minorEvents': ev, 'auditPct': audit});

  setUp(() async {
    final entries = [
      SpiInput.aCobExample,
      dept('Plant A', 'A-SMS (Steel melting)', 2400000, 3100000, 2, 1, 85),
      dept('Plant A', 'A-BF (Blast furnace)', 1900000, 2600000, 1, 0, 92),
      dept('Plant B', 'B-RMHP (Raw material)', 900000, 2300000, 6, 3, 70),
    ];
    SharedPreferences.setMockInitialValues({
      'current_user': jsonEncode({'username': 'abhin', 'name': 'Abhinav Kumar',
        'pno': '22061984', 'plant': 'SSO Ranchi', 'isAdmin': true}),
      'spi_v5_docs': jsonEncode([
        {'name': 'SAIL_SPI_Methodology_v5_Dec2026.docx', 'size': 1650000,
         'url': 'https://example.invalid/spi/m.docx', 'uploadedBy': 'abhin',
         'uploadedAt': '2026-12-22T11:40:00'},
      ]),
      'spi_v5_entries': jsonEncode(entries.map((e) => e.toJson()).toList()),
    });
    await LocalDB.init();
  });

  testWidgets('spi panel wide', (t) async {
    await shoot(t, const Size(1180, 2050), 'spi_panel_wide',
        const SpiPanel(actor: 'abhin'), act: () async {
      await t.tap(find.text('Load worked example (A-COB)'));
    });
  });

  testWidgets('regulations button', (t) async {
    final h = <String, dynamic>{'name': 'Structural corrosion on beams', 'regulation': 'FA 1948 S7A(2)(d)',
      'description': 'Visible: Rust and deterioration on elevated conveyor gallery beams.',
      'correctiveAction': 'Inspect and repair corroded members.'};
    await t.runAsync(() => StatutoryKb.attachLegalBasis({'hazards': [h]}, plant: 'ASP'));
    await shoot(t, const Size(700, 760), 'regs_dialog',
        Padding(padding: const EdgeInsets.all(20), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Structural corrosion on beams'),
          RegulationsButton(hazard: h, verified: true, verifiedBy: 'catalogue'),
        ])), dark: true, act: () async {
      await t.tap(find.byType(RegulationsButton));
    });
    await shoot(t, const Size(500, 120), 'regs_button',
        Padding(padding: const EdgeInsets.all(20), child: RegulationsButton(hazard: h, verified: true)), dark: true);
  });

  testWidgets('spi panel phone', (t) async {
    await shoot(t, const Size(400, 1500), 'spi_panel_phone',
        const SpiPanel(actor: 'abhin'), dark: true, act: () async {
      await t.tap(find.text('Load worked example (A-COB)'));
    });
  });
}
