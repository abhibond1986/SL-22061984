import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:safety_lens/screens/admin/statutory_kb_card.dart';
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
  testWidgets('kb card', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(() async {
      await _font('Roboto', ['$root/Roboto-Regular.ttf', '$root/Roboto-Medium.ttf', '$root/Roboto-Bold.ttf', '$root/Roboto-Black.ttf']);
      await _font('MaterialIcons', ['$root/MaterialIcons-Regular.otf']);
      await StatutoryKb.ensureLoaded();
    });
    expect(StatutoryKb.loaded, isNotNull);
    t.view.physicalSize = const Size(900, 1250);
    t.view.devicePixelRatio = 1.0;
    final key = GlobalKey();
    await t.runAsync(() async {
      await t.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'Roboto', useMaterial3: true),
        home: const Scaffold(body: SingleChildScrollView(padding: EdgeInsets.all(16),
            child: StatutoryKbCard(actor: 'abhin'))),
      )));
      await t.pump(const Duration(milliseconds: 200));
      await t.enterText(find.byType(TextField), 'oxygen cylinders stored with acetylene');
      await t.tap(find.text('Search'));
      for (var i = 0; i < 6; i++) { await Future.delayed(const Duration(milliseconds: 150)); await t.pump(const Duration(milliseconds: 100)); }
      final ro = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final im = await ro.toImage(pixelRatio: 1.0);
      final bd = await im.toByteData(format: ui.ImageByteFormat.png);
      File('/tmp/out/kb_card.png')..createSync(recursive: true)..writeAsBytesSync(bd!.buffer.asUint8List());
    });
    // Offline answer and prompt block from the real pack:
    final hits = StatutoryKb.loaded!.search('oxygen cylinders stored with acetylene', state: 'Jharkhand', limit: 5);
    File('/tmp/out/offline_answer.txt').writeAsStringSync(StatutoryKb.offlineAnswer('oxygen cylinders stored with acetylene', hits));
    File('/tmp/out/prompt_block.txt').writeAsStringSync(StatutoryKb.loaded!.render(hits, query: 'oxygen cylinders stored with acetylene', state: 'Jharkhand', maxChars: 600));
    final res = {'hazards': [
      {'name': 'Oxygen and acetylene cylinders stored together', 'description': 'Cylinders not chained, no separation between oxidant and fuel gas'},
      {'name': 'Unguarded conveyor tail pulley', 'description': 'Nip point exposed, no fencing'},
    ]};
    await t.runAsync(() => StatutoryKb.attachLegalBasis(res, plant: 'BSL'));
    File('/tmp/out/legal_basis.txt').writeAsStringSync((res['hazards'] as List).map((h) => '${h['name']} → ${h['legalBasis']}').join('\n'));
  });
}
