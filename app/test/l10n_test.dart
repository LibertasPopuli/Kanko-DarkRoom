import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:negatif/editor.dart';
import 'package:negatif/l10n.dart';
import 'package:negatif/mask.dart';
import 'package:negatif/panel.dart';
import 'package:negatif/presets.dart';
import 'package:negatif/shortcuts.dart';

/// Kodda geçen bütün arayüz metinleri.
Set<String> sources() {
  final all = <String>{
    for (final a in Act.values) a.label,
    for (final s in Sub.values) s.label,
    for (final c in [
      temp,
      tint,
      angle,
      ...lightControls,
      ...colourControls,
      ...effectControls,
      ...effectFine,
      ...detailControls,
      ...sharpenFine,
      ...lensManual,
      ...gradeMix,
      ...maskControls,
      maskFeather,
    ])
      c.label,
    for (final (name, _) in hslColours) name,
    for (final (_, name, _) in maskKinds) name,
    for (final p in builtInPresets) p.name,
  };
  // tr(...) içindeki ve sabit Control tanımlarındaki yazılar.
  final text = RegExp(r"'((?:[^'\\$]|\\.)*)'");
  Iterable<String> calls(String code) sync* {
    for (final m in RegExp(r'\btr\(').allMatches(code)) {
      var depth = 1, i = m.end, quoted = false;
      for (; depth > 0; i++) {
        final c = code[i];
        if (c == "'") quoted = !quoted;
        if (quoted) continue;
        if (c == '(') depth++;
        if (c == ')') depth--;
      }
      yield code.substring(m.end, i - 1);
    }
  }

  for (final f in Directory('lib').listSync().whereType<File>()) {
    if (f.path.endsWith('l10n.dart')) continue;
    final code = f.readAsStringSync();
    for (final call in calls(code)) {
      final args = call.split(RegExp(r',\s*\{')).first;
      for (final t in text.allMatches(args)) {
        // x['off'] gibi alan adları metin değildir.
        if (!args.substring(0, t.start).endsWith('[')) all.add(t[1]!);
      }
    }
    for (final m in RegExp(
      r"(?:Control|_c)\(\s*'\w+',\s*'([^']+)'",
    ).allMatches(code)) {
      all.add(m[1]!);
    }
  }
  final curve = File('lib/panel.dart').readAsStringSync();
  for (final m in RegExp(r"'(?:rgb|r|g|b)': \('([^']+)'").allMatches(curve)) {
    all.add(m[1]!);
  }
  // Motorun hataları: "Açıklama: {ayrıntı}".
  final rust = RegExp(r'(?:Err|format!|ok_or)\(\s*"([^"{]+)');
  for (final f in Directory('../engine/src').listSync().whereType<File>()) {
    if (!f.path.endsWith('.rs')) continue;
    final code = f.readAsStringSync().split('#[cfg(test)]').first;
    for (final m in rust.allMatches(code)) {
      final t = m[1]!.replaceFirst(RegExp(r':\s*$'), '');
      if (t.contains(' ') && !t.startsWith('../')) all.add(t);
    }
  }
  return all;
}

void main() {
  tearDown(() => language = 'tr');

  test('her metnin her dilde karşılığı var, fazlası yok', () {
    final want = sources();
    expect(want.length, greaterThan(150));
    for (final MapEntry(key: lang, value: table) in translations.entries) {
      expect(
        want.difference(table.keys.toSet()),
        isEmpty,
        reason: 'eksik $lang',
      );
      expect(
        table.keys.toSet().difference(want),
        isEmpty,
        reason: 'fazla $lang',
      );
      final slot = RegExp(r'\{\w+\}');
      Set<String> slots(String s) => {
        for (final m in slot.allMatches(s)) m[0]!,
      };
      for (final MapEntry(:key, :value) in table.entries) {
        expect(slots(value), slots(key), reason: key);
        expect(value, isNot(contains('#')), reason: key);
      }
    }
  });

  test('metin, sayı ve motor hataları dile uyar', () {
    expect(tr('Sil#boya'), 'Sil');
    expect(tr('{n} seçili', {'n': 3}), '3 seçili');
    expect(number(-1.25, 2), '−1,25');
    expect(number(-0.001, 2), '0,00');
    language = 'en';
    expect(tr('Sil#boya'), 'Erase');
    expect(tr('%{n}', {'n': 50}), '50%');
    expect(number(1.5, 1), '1.5');
    expect(trError('RAW açılamadı: x: y'), 'Could not open the RAW file: x: y');
    expect(trError('unknown'), 'unknown');
  });
}
