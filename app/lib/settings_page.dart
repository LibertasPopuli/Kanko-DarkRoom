import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'editor.dart';
import 'gallery.dart';
import 'l10n.dart';
import 'prefs.dart';
import 'shortcuts.dart';
import 'updater.dart';

/// Uygulama ayarları: dil, görünüm, kısayollar, güncelleme, hakkında.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.prefs,
    required this.updater,
    required this.editor,
    required this.onUpdate,
  });
  final Prefs prefs;
  final Updater updater;
  final Editor editor;

  /// Hazır güncellemeyi kurar ya da indirme sayfasını açar.
  final VoidCallback onUpdate;

  static final _version = PackageInfo.fromPlatform().then((i) => i.version);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([prefs, updater]),
    builder: (context, _) => CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.maybePop(context),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: const Color(0xFF131313),
            scrolledUnderElevation: 0,
            title: Text(tr('Ayarlar')),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              for (final part in [
                _general(),
                if (!isMobile) _shortcuts(context),
                // iOS'ta güncelleme yalnızca App Store'dan gelir.
                if (!Platform.isIOS) _update(),
                _about(context),
              ])
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: part,
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _group(String title, List<Widget> children, {Widget? action}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 24, 4, 8),
            child: SizedBox(
              height: 32,
              child: Row(
                children: [
                  Expanded(
                    child: Text(title, style: const TextStyle(fontSize: 16)),
                  ),
                  ?action,
                ],
              ),
            ),
          ),
          Material(
            color: const Color(0xFF1B1B1B),
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: Column(children: children),
          ),
        ],
      );

  Widget _general() => _group(tr('Genel'), [
    ListTile(
      title: Text(tr('Dil')),
      trailing: DropdownButton<String?>(
        value: prefs.language,
        underline: const SizedBox(),
        onChanged: (v) => prefs.language = v,
        items: [
          DropdownMenuItem(child: Text(tr('Sistem dili'))),
          for (final MapEntry(:key, :value) in languages.entries)
            DropdownMenuItem(value: key, child: Text(value)),
        ],
      ),
    ),
    SwitchListTile(
      title: Text(tr('Fotoğraf şeridi')),
      subtitle: Text(tr('Klasördeki diğer fotoğrafları altta göster')),
      value: prefs.strip,
      onChanged: (v) => prefs.strip = v,
    ),
    SwitchListTile(
      title: Text(tr('Histogram')),
      subtitle: Text(tr('Işık dağılımı grafiğini ayarların üstünde göster')),
      value: prefs.histogram,
      onChanged: (v) => prefs.histogram = v,
    ),
  ]);

  Widget _shortcuts(BuildContext context) => _group(
    tr('Kısayollar'),
    [
      for (final a in Act.values)
        ListTile(
          dense: true,
          title: Text(tr(a.label), style: const TextStyle(fontSize: 14)),
          trailing: _Key(prefs.shortcuts[a]?.toString()),
          onTap: () => _assign(context, a),
        ),
      for (final (label, key) in [
        (tr('Yıldız ver'), '0 – 5'),
        (tr('Fotoğraflar arasında gez'), '← →'),
        (tr('Seçili fotoğrafı aç, kırpma ve maskeyi bitir'), 'Enter'),
        (tr('Seçili lekeyi geri getir'), 'Delete'),
        (tr('Geri dön'), 'Esc'),
      ])
        ListTile(
          dense: true,
          title: Text(
            label,
            style: const TextStyle(fontSize: 14, color: Colors.white54),
          ),
          trailing: _Key(key, fixed: true),
        ),
    ],
    action: TextButton(
      onPressed: prefs.shortcuts.changed
          ? () {
              prefs.shortcuts.reset();
              prefs.changed();
            }
          : null,
      child: Text(tr('İlk hâline döndür')),
    ),
  );

  Future<void> _assign(BuildContext context, Act a) async {
    final r = await showDialog<({Combo? combo})>(
      context: context,
      builder: (_) => ShortcutDialog(act: a, shortcuts: prefs.shortcuts),
    );
    if (r == null) return;
    prefs.shortcuts.assign(a, r.combo);
    prefs.changed();
  }

  Widget _update() {
    final (text, label, action) = switch (updater.status) {
      UpdateStatus.idle => (
        tr('Açılışta kendiliğinden denetlenir'),
        tr('Şimdi denetle'),
        updater.check,
      ),
      UpdateStatus.checking => (tr('Denetleniyor…'), null, null),
      UpdateStatus.upToDate => (
        tr('Uygulama güncel'),
        tr('Şimdi denetle'),
        updater.check,
      ),
      UpdateStatus.failed => (
        tr('Güncelleme denetlenemedi. İnternet bağlantını kontrol et.'),
        tr('Şimdi denetle'),
        updater.check,
      ),
      UpdateStatus.downloading => (tr('Güncelleme indiriliyor…'), null, null),
      UpdateStatus.ready => (
        tr('Sürüm {n} hazır. Uygulamayı kapatınca kurulacak.', {
          'n': updater.latest ?? '',
        }),
        tr('Şimdi yeniden başlat'),
        onUpdate,
      ),
      UpdateStatus.available => (
        tr('Yeni sürüm var: {n}', {'n': updater.latest ?? ''}),
        tr('İndirme sayfası'),
        onUpdate,
      ),
    };
    return _group(tr('Güncelleme'), [
      ListTile(
        title: Text(text, style: const TextStyle(fontSize: 14)),
        trailing: label == null
            ? null
            : TextButton(onPressed: action, child: Text(label)),
      ),
    ]);
  }

  Widget _about(BuildContext context) => _group(tr('Hakkında'), [
    FutureBuilder(
      future: _version,
      builder: (_, v) => _line(tr('Sürüm'), v.data ?? ''),
    ),
    if (editor.photo case final photo?) ...[
      _line(tr('Ekran kartı'), photo.info.gpu),
      _line(
        tr('Fotoğrafı son çizme süresi'),
        '${editor.frameTime?.inMilliseconds ?? '–'} ms',
      ),
    ],
    _line(tr('Lens ölçümleri'), 'Lensfun (CC BY-SA 3.0)'),
    ListTile(
      title: Text(tr('Kaynak kodu'), style: const TextStyle(fontSize: 14)),
      trailing: const Icon(Icons.open_in_new, size: 18),
      onTap: () => launchUrl(
        Uri.https('github.com', '/LibertasPopuli/Kanko-DarkRoom'),
        mode: LaunchMode.externalApplication,
      ),
    ),
  ]);

  Widget _line(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    child: Row(
      children: [
        Text(label),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: const TextStyle(color: Colors.white60),
          ),
        ),
      ],
    ),
  );
}

class _Key extends StatelessWidget {
  const _Key(this.text, {this.fixed = false});
  final String? text;
  final bool fixed;

  @override
  Widget build(BuildContext context) => text == null
      ? Text(
          tr('Ata'),
          style: const TextStyle(fontSize: 13, color: Colors.white38),
        )
      : Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: fixed ? null : const Color(0xFF2C2C2C),
            border: Border.all(color: Colors.white12),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            text!,
            style: TextStyle(
              fontSize: 13,
              color: fixed ? Colors.white54 : Colors.white,
            ),
          ),
        );
}

/// Basılan tuşu dinler. Kısayolu kaldırmak için `combo: null`, vazgeçilirse
/// null döner.
class ShortcutDialog extends StatefulWidget {
  const ShortcutDialog({super.key, required this.act, required this.shortcuts});
  final Act act;
  final KeyMap shortcuts;
  @override
  State<ShortcutDialog> createState() => _ShortcutDialogState();
}

class _ShortcutDialogState extends State<ShortcutDialog> {
  final _focus = FocusNode();
  late Combo? _combo = widget.shortcuts[widget.act];

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final k = e.logicalKey;
    // Pencere klavyeyle de kullanılabilsin.
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.tab) {
      return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent) {
      if (k == LogicalKeyboardKey.enter && _ok) {
        Navigator.pop(context, (combo: _combo));
      } else if (Combo.pressed(k) case final c?) {
        setState(() => _combo = c);
      }
    }
    return KeyEventResult.handled;
  }

  bool get _ok => _combo != null && !_combo!.reserved;

  @override
  Widget build(BuildContext context) {
    final c = _combo;
    final other = c == null
        ? null
        : widget.shortcuts.owner(c, except: widget.act);
    return AlertDialog(
      title: Text(tr(widget.act.label)),
      content: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _key,
        child: GestureDetector(
          onTap: _focus.requestFocus,
          child: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  tr('Kullanmak istediğin tuşlara bas.'),
                  style: const TextStyle(color: Colors.white60),
                ),
                const SizedBox(height: 20),
                Text(
                  c?.toString() ?? '…',
                  style: const TextStyle(fontSize: 28),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 44,
                  child: Text(
                    c != null && c.reserved
                        ? tr('Bu tuşun sabit bir görevi var, başkasını dene.')
                        : other != null
                        ? tr(
                            'Bu kısayol şu an "{ad}" için. Kaydedersen ondan alınır.',
                            {'ad': tr(other.label)},
                          )
                        : '',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        if (widget.shortcuts[widget.act] != null)
          TextButton(
            onPressed: () => Navigator.pop(context, (combo: null)),
            child: Text(tr('Kısayolu kaldır')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Vazgeç')),
        ),
        FilledButton(
          onPressed: _ok ? () => Navigator.pop(context, (combo: _combo)) : null,
          child: Text(tr('Kaydet')),
        ),
      ],
    );
  }
}
