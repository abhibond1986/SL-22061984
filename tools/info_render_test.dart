import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:safety_lens/services/statutory_kb.dart';
import 'package:safety_lens/widgets/statutory_info.dart';

Future<void> _font(String family, List<String> files) async {
  final l = FontLoader(family);
  for (final f in files) { l.addFont(Future.value(ByteData.view(File(f).readAsBytesSync().buffer))); }
  await l.load();
}

void main() {
  final root = '/tmp/fl/flutter/bin/cache/artifacts/material_fonts';
  final hazards = <Map<String, dynamic>>[
    {'name': 'Fugitive dust emission', 'regulation': 'FA 1948 S14',
     'description': 'Visible: Grey dust plume rising from background stacks. Inhalation hazard for workers.',
     'correctiveAction': 'Install exhaust ventilation at transfer points and maintain dust suppression systems.'},
    {'name': 'Structural corrosion on beams', 'regulation': 'FA 1948 S7A(2)(d)',
     'description': 'Visible: Rust and deterioration on elevated conveyor gallery beams. Risk of structural failure or collapse.',
     'correctiveAction': 'Inspect and repair corroded members; apply protective coatings.'},
  ];
  Future<void> shot(WidgetTester t, GlobalKey key, String name) async {
    final ro = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final im = await ro.toImage(pixelRatio: 1.0);
    final bd = await im.toByteData(format: ui.ImageByteFormat.png);
    File('/tmp/out/$name.png')..createSync(recursive: true)..writeAsBytesSync(bd!.buffer.asUint8List());
  }
  testWidgets('info popup', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(() async {
      await _font('Roboto', ['$root/Roboto-Regular.ttf', '$root/Roboto-Medium.ttf', '$root/Roboto-Bold.ttf', '$root/Roboto-Black.ttf', '$root/Roboto-Italic.ttf']);
      await _font('MaterialIcons', ['$root/MaterialIcons-Regular.otf']);
      await StatutoryKb.attachLegalBasis({'hazards': hazards}, plant: 'ASP');
    });
    t.view.physicalSize = const Size(1000, 900);
    t.view.devicePixelRatio = 1.0;
    final key = GlobalKey();
    await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true, brightness: Brightness.dark),
      home: Scaffold(body: Padding(padding: const EdgeInsets.all(20), child: SizedBox(width: 330,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final h in hazards) ...[
            Text('${h['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
            Row(children: [Text('${h['regulation']}'), if (h['regulationRef'] is Map)
              StatutoryInfoButton(refs: StatutoryInfoButton.refsOf(h['regulationRef']), heading: 'Cited regulation', subject: '${h['name']}', size: 14)]),
            LegalBasisLine(hazard: h),
            const SizedBox(height: 16),
          ]
        ])))),
    )));
    await t.pump();
    // Hover the first legal-basis "i".
    final icons = find.byIcon(Icons.info_outline_rounded);
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: Offset.zero);
    await g.moveTo(t.getCenter(icons.at(1)));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 300));
    await t.runAsync(() => shot(t, key, 'info_hover'));
    await g.moveTo(const Offset(900, 880));
    await t.pump(const Duration(seconds: 1));
    // Tap the second hazard's legal-basis "i" → dialog.
    await g.removePointer();
    await t.pump(const Duration(seconds: 2));
    await t.tap(icons.at(3));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    print('dialogs: ${find.byType(Dialog).evaluate().length}');
    await t.runAsync(() => shot(t, key, 'info_dialog'));
    File('/tmp/out/refs.txt').writeAsStringSync(hazards.map((h) => '${h['name']}: ${h['legalBasis']}\n  reg: ${(h['regulationRef'] as Map?)?['cite']}').join('\n'));
  });
}
