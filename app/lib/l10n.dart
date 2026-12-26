/// Arayüz dilleri. Kaynak dil Türkçedir: metinler kodda Türkçe yazılır, diğer
/// diller `lang/` altındaki tablolardan okunur.
///
/// Yeni dil: `lang/en.dart`'ı kopyalayıp çevir, aşağıdaki iki listeye ekle.
/// Eksik çeviri kalırsa `test/l10n_test.dart` söyler.
library;

import 'dart:io';

import 'lang/en.dart';

const languages = {'tr': 'Türkçe', 'en': 'English'};
const translations = {'en': en};

/// Ekranda kullanılan dil.
String language = 'tr';

/// Sistem dili bizde yoksa İngilizce.
String get systemLanguage {
  final code = Platform.localeName.split(RegExp('[_.-]')).first;
  return languages.containsKey(code) ? code : 'en';
}

/// [text]'in seçili dildeki karşılığı; `{ad}` yerlerine [args] konur.
///
/// Aynı Türkçe sözcük iki ayrı anlamda kullanılıyorsa `Sil#boya` gibi
/// ayrılır; # sonrası ekranda görünmez.
String tr(String text, [Map<String, Object> args = const {}]) {
  final table = translations[language];
  assert(
    table == null || table.containsKey(text),
    'Çevirisi yok ($language): $text',
  );
  var s = table?[text] ?? text.split('#').first;
  for (final MapEntry(:key, :value) in args.entries) {
    s = s.replaceAll('{$key}', '$value');
  }
  return s;
}

/// Motorun "Açıklama: ayrıntı" biçimindeki hata metni.
String trError(String text) {
  final table = translations[language];
  if (table == null) return text;
  final i = text.indexOf(': ');
  final head = i < 0 ? text : text.substring(0, i);
  return '${table[head] ?? head}${i < 0 ? '' : text.substring(i)}';
}

/// Dile uygun ondalık ayırıcı ve gerçek eksi işareti.
String number(double v, [int digits = 0]) {
  var s = v.toStringAsFixed(digits);
  if (double.parse(s) == 0) s = 0.0.toStringAsFixed(digits);
  s = s.replaceFirst('-', '−');
  return language == 'en' ? s : s.replaceFirst('.', ',');
}
