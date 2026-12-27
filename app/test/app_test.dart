// Bütün ekranlar her dilde ve her pencere biçiminde sığıyor mu, kısayollar
// ve tercihler çalışıyor mu?
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:negatif/editor.dart';
import 'package:negatif/l10n.dart';
import 'package:negatif/main.dart';
import 'package:negatif/panel.dart';
import 'package:negatif/prefs.dart';
import 'package:negatif/settings_page.dart';
import 'package:negatif/shortcuts.dart';

import 'editor_test.dart' show grey;

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('negatif'));
  tearDown(() {
    language = 'tr';
    dir.deleteSync(recursive: true);
  });

  Future<Editor> start(WidgetTester t, Prefs prefs) async {
    // Test yazı tipi her harfi kare çizer; gerçek genişlikler gerekiyor.
    final font = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
      'material_fonts/Roboto-Regular.ttf',
    ).readAsBytesSync();
    await (FontLoader(
      'Roboto',
    )..addFont(Future.value(ByteData.sublistView(font)))).load();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/package_info'),
      (_) async => {
        'appName': 'x',
        'packageName': 'x',
        'version': '1.2.3',
        'buildNumber': '1',
      },
    );
    addTearDown(t.view.reset);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 800);
    final photo = await grey(dir);
    await t.pumpWidget(NegatifApp(prefs: prefs, initial: photo.path));
    for (var i = 0; i < 400 && find.byType(Panel).evaluate().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      await t.pump();
    }
    return t.widget<Panel>(find.byType(Panel)).editor;
  }

  /// Uygulamayı kapatıp arkada kalan yazmaları bekler.
  Future<void> stop(WidgetTester t, Editor e, Prefs prefs) async {
    await e.flush();
    await prefs.save();
    await t.pumpWidget(const SizedBox());
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }

  testWidgets('her ekran her boyda ve dilde sığar', (t) async {
    await t.runAsync(() async {
      final prefs = Prefs(dir);
      final e = await start(t, prefs);
      ToolBarStrip bar() => t.widget(find.byType(ToolBarStrip));
      Future<void> look(String what) async {
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(t.takeException(), isNull, reason: what);
      }

      prefs.strip = prefs.histogram = true;
      for (final lang in languages.keys) {
        prefs.language = lang;
        for (final size in const [
          Size(1280, 800),
          Size(900, 1400),
          Size(360, 740),
          Size(740, 360),
          Size(1920, 1080),
        ]) {
          t.view.physicalSize = size;
          await look('$lang $size');
          for (final tool in Tool.values) {
            bar().onSelect(tool);
            await look('$lang $size $tool');
            expect(bar().selected, tool);
            for (final sub in tool.subs) {
              t.widget<Panel>(find.byType(Panel)).onSub(sub);
              await look('$lang $size $sub');
            }
          }
          for (final kind in ['linear', 'radial', 'brush']) {
            e.addMask(kind);
            await look('$lang $size maske $kind');
          }
          // Aramayı beklemeden yalnızca paneli.
          e
            ..changeMask({'kind': 'sky'})
            ..selectMask(2);
          await look('$lang $size maske sky');
          e.resetAll();
          await t.tap(find.byTooltip(tr('Diğer')).last);
          await look('$lang $size menü');
          if (find.text(tr('Ayarlar')).evaluate().isNotEmpty) {
            await t.tap(find.text(tr('Ayarlar')));
          } else {
            await t.tapAt(const Offset(5, 5));
            await look('$lang $size menü kapandı');
            await t.tap(find.byTooltip(tr('Ayarlar')));
          }
          await look('$lang $size ayarlar açılıyor');
          expect(find.byType(SettingsPage), findsOneWidget);
          expect(find.text(tr('Dil')), findsOneWidget);
          await t.drag(find.byType(ListView).last, const Offset(0, -3000));
          await look('$lang $size ayarların sonu');
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
          await look('$lang $size ayarlar kapanıyor');
          expect(find.byType(SettingsPage), findsNothing);
        }
      }
      await stop(t, e, prefs);
    });
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('kısayollar atanır, çakışma çözülür ve hatırlanır', (t) async {
    await t.runAsync(() async {
      final prefs = Prefs(dir);
      final e = await start(t, prefs);
      Future<void> press(LogicalKeyboardKey k) async {
        await t.sendKeyEvent(k);
        await t.pump();
        await t.pump(const Duration(seconds: 1));
      }

      await press(LogicalKeyboardKey.keyM);
      expect(e.masking, isTrue);
      await press(LogicalKeyboardKey.keyM);
      expect(e.masking, isFalse);

      // Ayarlardan: Maske = R (kırpmanın tuşu).
      await t.tap(find.byTooltip('Ayarlar'));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await t.scrollUntilVisible(
        find.widgetWithText(ListTile, 'Maske'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.ensureVisible(find.widgetWithText(ListTile, 'Maske'));
      await t.pump();
      await t.tap(find.widgetWithText(ListTile, 'Maske'));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await press(LogicalKeyboardKey.arrowLeft);
      expect(find.textContaining('sabit bir görevi'), findsOneWidget);
      await press(LogicalKeyboardKey.keyR);
      expect(find.textContaining('şu an "Kırp" için'), findsOneWidget);
      await press(LogicalKeyboardKey.enter);
      expect(find.byType(ShortcutDialog), findsNothing);
      await press(LogicalKeyboardKey.escape);
      expect(find.byType(SettingsPage), findsNothing);

      await press(LogicalKeyboardKey.keyM);
      expect(e.masking, isFalse);
      await press(LogicalKeyboardKey.keyR);
      expect((e.masking, e.cropping), (true, false));
      prefs.language = 'en';
      await stop(t, e, prefs);

      final again = Prefs(dir);
      await again.load();
      expect(again.language, 'en');
      expect(again.shortcuts[Act.crop], isNull);
      expect('${again.shortcuts[Act.mask]}', 'R');
      expect('${again.shortcuts[Act.save]}', 'Ctrl+E');
    });
  });

  test(
    'dil: eski sürümden Türkçe kalır, kurulumdaki seçim bir kez uygulanır',
    () async {
      final file = File('${dir.path}/prefs.json');
      final installed = File('${dir.path}/language.txt');
      file.writeAsStringSync('{"lastFolder":"/a"}');
      final p = Prefs(dir);
      await p.load(installed: installed);
      expect((p.language, p.lastFolder, language), ('tr', '/a', 'tr'));
      installed.writeAsStringSync('en');
      await p.load(installed: installed);
      expect((p.language, language), ('en', 'en'));
      expect(installed.existsSync(), isFalse);
      p.language = null;
      await p.save();
      final again = Prefs(dir);
      await again.load(installed: installed);
      expect((again.language, again.lastFolder), (null, '/a'));
    },
  );
}
