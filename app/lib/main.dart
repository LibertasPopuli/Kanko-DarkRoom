import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'editor.dart';
import 'panel.dart';
import 'photo_view.dart';
import 'presets.dart';
import 'updater.dart';

void main(List<String> args) => runApp(NegatifApp(initial: args.firstOrNull));

class NegatifApp extends StatelessWidget {
  const NegatifApp({super.key, this.initial});

  /// Komut satırından verilen fotoğraf ("birlikte aç" için).
  final String? initial;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Kanko DarkRoom',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: const ColorScheme.dark(
        primary: Color(0xFFE8A657),
        secondaryContainer: Color(0xFF5A4326),
        onSecondaryContainer: Color(0xFFFFE3C2),
        surface: Color(0xFF1C1C1C),
      ),
      // Renk algısını etkilememesi için nötr gri.
      scaffoldBackgroundColor: const Color(0xFF121212),
      sliderTheme: const SliderThemeData(
        trackHeight: 2,
        thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7),
        overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
      ),
    ),
    home: EditorPage(initial: initial),
  );
}

final _mobile = Platform.isAndroid || Platform.isIOS;

const _raw = [
  'cr2', 'cr3', 'crw', 'nef', 'nrw', 'arw', 'sr2', 'raf', 'dng', 'orf', //
  'rw2', 'pef', 'srw', 'x3f', '3fr', 'iiq', 'rwl', 'kdc', 'dcr', 'erf',
];
const _standard = [
  'jpg',
  'jpeg',
  'png',
  'tif',
  'tiff',
  'webp',
  'bmp',
  'gif',
  'heic',
  'heif',
  'hif',
  'avif',
];

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, this.initial});
  final String? initial;
  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final editor = Editor();
  final updater = Updater();
  final presets = PresetStore();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    editor.addListener(_showError);
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        await editor.flush();
        // Hazır güncelleme, uygulama kapanırken sessizce kurulur.
        await updater.install(relaunch: false);
        return AppExitResponse.exit;
      },
    );
    unawaited(presets.load());
    if (kReleaseMode) unawaited(updater.check());
    if (widget.initial case final path?) {
      WidgetsBinding.instance.addPostFrameCallback((_) => editor.open(path));
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    updater.dispose();
    editor.dispose();
    super.dispose();
  }

  void _showError() {
    if (editor.error case final e?) {
      editor.clearError();
      _say(e);
    }
  }

  void _say(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _open() async {
    if (editor.busy != null) return;
    final exts = [..._raw, ..._standard];
    final file = await openFile(
      acceptedTypeGroups: [
        // Android RAW uzantılarını tanımadığı için orada tüm dosyalar gösterilir.
        if (!Platform.isAndroid)
          XTypeGroup(
            label: 'Fotoğraflar',
            extensions: [...exts, ...exts.map((e) => e.toUpperCase())],
            uniformTypeIdentifiers: const ['public.image'],
          ),
      ],
    );
    if (file != null) await editor.open(file.path);
  }

  Future<void> _export() async {
    final photo = editor.photo;
    if (photo == null || editor.busy != null) return;
    final name = '${p.basenameWithoutExtension(photo.path)}-darkroom.jpg';
    if (_mobile) {
      final tmp = p.join((await getTemporaryDirectory()).path, name);
      if (!await editor.export(tmp)) return;
      try {
        await Gal.putImage(tmp);
        _say('Galeriye kaydedildi');
      } on GalException catch (e) {
        _say('Galeriye kaydedilemedi: ${e.type.message}');
      } finally {
        await File(tmp).delete();
      }
      return;
    }
    final to = await getSaveLocation(
      suggestedName: name,
      initialDirectory: p.dirname(photo.path),
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'JPEG',
          extensions: ['jpg', 'jpeg'],
          uniformTypeIdentifiers: ['public.jpeg'],
        ),
      ],
    );
    if (to == null) return;
    final path = p.extension(to.path).isEmpty ? '${to.path}.jpg' : to.path;
    if (await editor.export(path)) _say('Kaydedildi: $path');
  }

  Future<void> _checkUpdates() async {
    await updater.check();
    if (!mounted) return;
    if (updater.status == UpdateStatus.upToDate) {
      _say('Güncelsin: sürüm ${updater.current}');
    } else if (updater.status == UpdateStatus.failed) {
      _say('Güncelleme denetlenemedi. İnternet bağlantını kontrol et.');
    }
  }

  Future<void> _applyUpdate() async {
    if (updater.status == UpdateStatus.available) {
      await launchUrl(updater.page, mode: LaunchMode.externalApplication);
      return;
    }
    if (editor.busy != null) return;
    await editor.flush();
    if (await updater.install(relaunch: true)) exit(0);
    _say('Güncelleme başlatılamadı');
  }

  Widget _updateBar() {
    final (text, action) = switch (updater.status) {
      UpdateStatus.ready => (
        'Sürüm ${updater.latest} hazır. Uygulamayı kapatınca kurulacak.',
        'Şimdi yeniden başlat',
      ),
      UpdateStatus.available => (
        'Yeni sürüm var: ${updater.latest}',
        'İndirme sayfası',
      ),
      UpdateStatus.downloading => ('Güncelleme indiriliyor…', null),
      _ => (null, null),
    };
    if (text == null) return const SizedBox.shrink();
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Row(
          children: [
            Expanded(child: Text(text)),
            if (action != null)
              TextButton(onPressed: _applyUpdate, child: Text(action)),
          ],
        ),
      ),
    );
  }

  void _copy() {
    if (!editor.ready) return;
    editor.copySettings();
    _say('Ayarlar kopyalandı');
  }

  void _endCrop() => editor.cropping = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: editor,
    builder: (context, _) => _page(context),
  );

  Widget _page(BuildContext context) => CallbackShortcuts(
    bindings: {
      for (final meta in [true, false]) ...{
        SingleActivator(LogicalKeyboardKey.keyO, meta: meta, control: !meta):
            _open,
        SingleActivator(LogicalKeyboardKey.keyE, meta: meta, control: !meta):
            _export,
        SingleActivator(LogicalKeyboardKey.keyZ, meta: meta, control: !meta):
            editor.undo,
        SingleActivator(
          LogicalKeyboardKey.keyZ,
          meta: meta,
          control: !meta,
          shift: true,
        ): editor.redo,
        SingleActivator(LogicalKeyboardKey.keyY, meta: meta, control: !meta):
            editor.redo,
        SingleActivator(
          LogicalKeyboardKey.keyC,
          meta: meta,
          control: !meta,
          shift: true,
        ): _copy,
        SingleActivator(
          LogicalKeyboardKey.keyV,
          meta: meta,
          control: !meta,
          shift: true,
        ): editor.pasteSettings,
      },
      const SingleActivator(LogicalKeyboardKey.keyR): () =>
          editor.cropping = !editor.cropping,
      if (editor.cropping) ...{
        const SingleActivator(LogicalKeyboardKey.enter): _endCrop,
        const SingleActivator(LogicalKeyboardKey.escape): _endCrop,
      },
    },
    child: Focus(
      autofocus: true,
      child: Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) {
              final wide = box.maxWidth > 720;
              final view = Expanded(
                child: Column(
                  children: [
                    _toolbar(),
                    ListenableBuilder(
                      listenable: updater,
                      builder: (_, _) => _updateBar(),
                    ),
                    Expanded(child: _viewer()),
                  ],
                ),
              );
              if (editor.photo == null) return Row(children: [view]);
              final panel = Material(
                color: Theme.of(context).colorScheme.surface,
                child: editor.cropping
                    ? CropPanel(editor: editor)
                    : Panel(editor: editor, presets: presets),
              );
              return wide
                  ? Row(
                      children: [
                        view,
                        SizedBox(width: 300, child: panel),
                      ],
                    )
                  : Column(
                      children: [
                        view,
                        SizedBox(height: box.maxHeight * 0.42, child: panel),
                      ],
                    );
            },
          ),
        ),
      ),
    ),
  );

  Widget _toolbar() {
    final ready = editor.ready;
    return IconButtonTheme(
      data: const IconButtonThemeData(
        style: ButtonStyle(visualDensity: VisualDensity.compact),
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Aç',
              onPressed: editor.busy == null ? _open : null,
              icon: const Icon(Icons.folder_open),
            ),
            Expanded(
              child: Text(
                editor.photo == null
                    ? 'Kanko DarkRoom'
                    : p.basename(editor.photo!.path),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: 'Geri al (Ctrl+Z)',
              onPressed: ready && editor.canUndo ? editor.undo : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: 'Yinele (Ctrl+Y)',
              onPressed: ready && editor.canRedo ? editor.redo : null,
              icon: const Icon(Icons.redo),
            ),
            IconButton(
              tooltip: 'Kırp ve döndür (R)',
              isSelected: editor.cropping,
              onPressed: ready
                  ? () => editor.cropping = !editor.cropping
                  : null,
              icon: const Icon(Icons.crop),
            ),
            IconButton(
              tooltip: 'Önce / sonra',
              isSelected: editor.showOriginal,
              onPressed: ready && !editor.cropping
                  ? () => editor.showOriginal = !editor.showOriginal
                  : null,
              icon: const Icon(Icons.compare),
            ),
            IconButton(
              tooltip: 'JPEG olarak kaydet',
              onPressed: ready ? _export : null,
              icon: const Icon(Icons.save_alt),
            ),
            PopupMenuButton<void>(
              tooltip: 'Diğer',
              itemBuilder: (_) => [
                PopupMenuItem(
                  enabled: ready,
                  onTap: _copy,
                  child: const Text('Ayarları kopyala (Ctrl+Shift+C)'),
                ),
                PopupMenuItem(
                  enabled: ready && editor.canPaste,
                  onTap: editor.pasteSettings,
                  child: const Text('Ayarları yapıştır (Ctrl+Shift+V)'),
                ),
                PopupMenuItem(
                  enabled: ready && editor.edited,
                  onTap: editor.resetAll,
                  child: const Text('Tüm ayarları sıfırla'),
                ),
                // iOS'ta güncelleme yalnızca App Store'dan gelir.
                if (!Platform.isIOS)
                  PopupMenuItem(
                    onTap: _checkUpdates,
                    child: const Text('Güncellemeleri denetle'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _viewer() => Stack(
    fit: StackFit.expand,
    children: [
      if (editor.photo case final photo?)
        PhotoView(key: ObjectKey(photo), editor: editor)
      else if (editor.busy == null && editor.photo == null)
        Center(
          child: FilledButton.icon(
            onPressed: _open,
            icon: const Icon(Icons.folder_open),
            label: const Text('Fotoğraf aç'),
          ),
        ),
      if (editor.busy case final label?)
        ColoredBox(
          color: Colors.black54,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(label),
              ],
            ),
          ),
        ),
    ],
  );
}
