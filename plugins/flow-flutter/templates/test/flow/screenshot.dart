// Screenshots from widget tests (flow-flutter). Renders what the test pumped with real fonts and saves a
// PNG to build/flow_screenshots/<name>.png, so the acceptance criteria can be checked by looking at it.
// No device or emulator needed. Usage in a widget test:
//
//   testWidgets('home shows the coins', (tester) async {
//     phoneSize(tester);
//     await tester.pumpWidget(const MyApp());
//     expect(find.text('Coins: 20'), findsOneWidget);
//     await screenshot(tester, '12-home');
//   });
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

bool _fontsLoaded = false;

/// A phone in portrait (393 x 852 logical pixels at 3x), reset after the test.
void phoneSize(
  WidgetTester tester, {
  Size logical = const Size(393, 852),
  double ratio = 3,
}) {
  tester.view.physicalSize = logical * ratio;
  tester.view.devicePixelRatio = ratio;
  addTearDown(tester.view.reset);
}

/// Loads Roboto and Material Icons from the Flutter SDK and the app's own fonts (FontManifest.json), so
/// screenshots show text instead of the test font's boxes.
Future<void> loadFonts() async {
  if (_fontsLoaded) return;
  final fonts = _materialFontsDir();
  if (fonts != null) {
    final roboto = FontLoader('Roboto');
    for (final f in [
      'Roboto-Regular.ttf',
      'Roboto-Medium.ttf',
      'Roboto-Bold.ttf',
    ]) {
      final file = File('${fonts.path}/$f');
      if (file.existsSync()) {
        roboto.addFont(
          Future.value(ByteData.sublistView(file.readAsBytesSync())),
        );
      }
    }
    await roboto.load();
    final icons = File('${fonts.path}/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(
            Future.value(ByteData.sublistView(icons.readAsBytesSync())),
          ))
          .load();
    }
  }
  try {
    final manifest =
        json.decode(await rootBundle.loadString('FontManifest.json'))
            as List<dynamic>;
    for (final family in manifest.cast<Map<String, dynamic>>()) {
      final loader = FontLoader(family['family'] as String);
      for (final font
          in (family['fonts'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        loader.addFont(rootBundle.load(font['asset'] as String));
      }
      await loader.load();
    }
  } catch (_) {
    // no app fonts
  }
  _fontsLoaded = true;
}

Directory? _materialFontsDir() {
  final roots = <String>[
    if (Platform.environment['FLUTTER_ROOT'] != null)
      Platform.environment['FLUTTER_ROOT']!,
    // flutter_tester runs from <flutter>/bin/cache/artifacts/engine/<platform>/
    if (Platform.resolvedExecutable.contains('/bin/cache/'))
      Platform.resolvedExecutable.substring(
        0,
        Platform.resolvedExecutable.indexOf('/bin/cache/'),
      ),
  ];
  for (final root in roots) {
    final dir = Directory('$root/bin/cache/artifacts/material_fonts');
    if (dir.existsSync()) return dir;
  }
  return null;
}

/// Saves the current screen as `build/flow_screenshots/<name>.png` and returns its path.
Future<String> screenshot(WidgetTester tester, String name) async {
  await loadFonts();
  await tester.pump();
  final view = tester.binding.renderViews.first;
  // The root layer already scales by the device pixel ratio, so capture its physical size at 1x.
  final layer = view.debugLayer! as OffsetLayer;
  final size = tester.view.physicalSize;
  final bytes = await tester.runAsync(() async {
    final image = await layer.toImage(Offset.zero & size);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  final dir = Directory('build/flow_screenshots')..createSync(recursive: true);
  final file = File('${dir.path}/$name.png')..writeAsBytesSync(bytes!);
  // ignore: avoid_print
  print('SCREENSHOT ${file.absolute.path}');
  return file.path;
}
