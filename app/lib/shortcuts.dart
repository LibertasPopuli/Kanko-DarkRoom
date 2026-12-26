import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'l10n.dart';

typedef _K = LogicalKeyboardKey;

/// Bir kısayolun geçerli olduğu ekran.
enum Scope { both, gallery, editor }

/// Kısayol atanabilen işler. Adlar tercih dosyasına yazılır, değiştirme.
enum Act {
  openFolder('Klasör aç', Scope.both, Combo(_K.keyO, ctrl: true, shift: true)),
  openFiles('Fotoğraf aç', Scope.both, Combo(_K.keyO, ctrl: true)),
  save('Kaydet', Scope.both, Combo(_K.keyE, ctrl: true)),
  copy(
    'Ayarları kopyala',
    Scope.editor,
    Combo(_K.keyC, ctrl: true, shift: true),
  ),
  paste(
    'Ayarları yapıştır',
    Scope.both,
    Combo(_K.keyV, ctrl: true, shift: true),
  ),
  reject('Ele', Scope.both, Combo(_K.keyX)),
  selectAll('Tümünü seç', Scope.gallery, Combo(_K.keyA, ctrl: true)),
  undo('Geri al', Scope.editor, Combo(_K.keyZ, ctrl: true)),
  redo('Yinele', Scope.editor, Combo(_K.keyY, ctrl: true)),
  gallery('Galeri', Scope.editor, Combo(_K.keyG)),
  compare('Önce / sonra', Scope.editor, Combo(_K.keyB)),
  strip('Fotoğraf şeridi', Scope.editor, Combo(_K.keyF)),
  look('Görünüm', Scope.editor, null),
  light('Işık', Scope.editor, null),
  colour('Renk', Scope.editor, null),
  detail('Detay', Scope.editor, null),
  effects('Efekt', Scope.editor, null),
  lens('Lens', Scope.editor, null),
  crop('Kırp', Scope.editor, Combo(_K.keyR)),
  heal('Leke', Scope.editor, Combo(_K.keyH)),
  mask('Maske', Scope.editor, Combo(_K.keyM));

  const Act(this.label, this.scope, this.initial);
  final String label;
  final Scope scope;
  final Combo? initial;

  bool overlaps(Act other) =>
      scope == other.scope || scope == Scope.both || other.scope == Scope.both;
}

final _apple = Platform.isMacOS || Platform.isIOS;

/// Tuş bileşimi. [ctrl], Apple'da ⌘ tuşudur.
@immutable
class Combo {
  const Combo(
    this.key, {
    this.ctrl = false,
    this.shift = false,
    this.alt = false,
  });
  final LogicalKeyboardKey key;
  final bool ctrl, shift, alt;

  static Combo? fromJson(Object? j) => switch (j) {
    [final int id, final int mods] => Combo(
      LogicalKeyboardKey(id),
      ctrl: mods & 1 != 0,
      shift: mods & 2 != 0,
      alt: mods & 4 != 0,
    ),
    _ => null,
  };
  List<int> toJson() => [
    key.keyId,
    (ctrl ? 1 : 0) | (shift ? 2 : 0) | (alt ? 4 : 0),
  ];

  /// Basılan tuştan; yalnızca Ctrl gibi bir tuşa basıldıysa null.
  static Combo? pressed(LogicalKeyboardKey key) {
    final k = HardwareKeyboard.instance;
    if (_modifiers.contains(key)) return null;
    return Combo(
      key,
      ctrl: _apple ? k.isMetaPressed : k.isControlPressed,
      shift: k.isShiftPressed,
      alt: k.isAltPressed,
    );
  }

  /// Uygulamanın sabit tuşları; başka işe atanamaz.
  bool get reserved =>
      _fixed.contains(key) ||
      (!ctrl && !alt && !shift && ratingKeys.any((r) => r.contains(key)));

  SingleActivator activator({bool repeat = false}) => SingleActivator(
    key,
    control: ctrl && !_apple,
    meta: ctrl && _apple,
    shift: shift,
    alt: alt,
    includeRepeats: repeat,
  );

  @override
  bool operator ==(Object other) =>
      other is Combo &&
      other.key == key &&
      other.ctrl == ctrl &&
      other.shift == shift &&
      other.alt == alt;
  @override
  int get hashCode => Object.hash(key, ctrl, shift, alt);

  @override
  String toString() => [
    if (ctrl) _apple ? '⌘' : 'Ctrl',
    if (alt) _apple ? '⌥' : 'Alt',
    if (shift) _apple ? '⇧' : 'Shift',
    // Türkçe klavyede i ile ı ayrı tuşlar.
    key == _K.keyI && language == 'tr' ? 'İ' : key.keyLabel,
  ].join('+');
}

const ratingKeys = [
  [_K.digit0, _K.numpad0],
  [_K.digit1, _K.numpad1],
  [_K.digit2, _K.numpad2],
  [_K.digit3, _K.numpad3],
  [_K.digit4, _K.numpad4],
  [_K.digit5, _K.numpad5],
];
final _fixed = {
  _K.arrowLeft, _K.arrowRight, _K.arrowUp, _K.arrowDown, //
  _K.escape, _K.enter, _K.numpadEnter, _K.tab, _K.space, _K.delete,
};
final _modifiers = {
  _K.controlLeft, _K.controlRight, _K.shiftLeft, _K.shiftRight, //
  _K.altLeft, _K.altRight, _K.altGraph, _K.metaLeft, _K.metaRight,
  _K.capsLock, _K.numLock, _K.fn,
};

/// Kullanıcının atadığı kısayollar; yalnızca varsayılandan farkları tutar.
class KeyMap {
  final Map<Act, Combo?> _own = {};

  Combo? operator [](Act a) => _own.containsKey(a) ? _own[a] : a.initial;
  bool get changed => _own.isNotEmpty;

  /// Bu bileşimi aynı ekranda kullanan başka iş.
  Act? owner(Combo c, {required Act except}) => Act.values
      .where((a) => a != except && a.overlaps(except) && this[a] == c)
      .firstOrNull;

  /// [c]'yi atar; aynı bileşimi kullanan iş kısayolsuz kalır.
  void assign(Act a, Combo? c) {
    while (c != null) {
      final other = owner(c, except: a);
      if (other == null) break;
      _put(other, null);
    }
    _put(a, c);
  }

  void _put(Act a, Combo? c) => c == a.initial ? _own.remove(a) : _own[a] = c;
  void reset() => _own.clear();

  /// Düğme ipucu: "Galeri (G)".
  String tip(Act a) {
    final c = this[a];
    return c == null ? tr(a.label) : '${tr(a.label)} ($c)';
  }

  void load(Object? j) {
    if (j is! Map) return;
    for (final a in Act.values) {
      if (j.containsKey(a.name)) _put(a, Combo.fromJson(j[a.name]));
    }
  }

  Map<String, Object?> toJson() => {
    for (final e in _own.entries) e.key.name: e.value,
  };
}
