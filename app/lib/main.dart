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
import 'engine.dart';
import 'gallery.dart';
import 'library.dart';
import 'panel.dart';
import 'photo_view.dart';
import 'prefs.dart';
import 'presets.dart';
import 'store.dart';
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

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, this.initial});
  final String? initial;
  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final _store = EditStore();
  late final library = Library(_store);
  late final editor = Editor(store: _store, onLeave: library.updateThumb);
  final prefs = Prefs();
  final _grid = GlobalKey<GalleryState>();

  /// Galeri mi, düzenleyici mi görünüyor?
  bool _browsing = false;
  final updater = Updater();
  final presets = PresetStore();
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    editor.addListener(_showError);
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        await editor.leave();
        // Hazır güncelleme, uygulama kapanırken sessizce kurulur.
        await updater.install(relaunch: false);
        return AppExitResponse.exit;
      },
    );
    unawaited(presets.load());
    if (kReleaseMode) unawaited(updater.check());
    unawaited(_start());
  }

  Future<void> _start() async {
    await prefs.load();
    if (!mounted) return;
    if (widget.initial case final path?) return _openFile(path);
    final last = prefs.lastFolder;
    if (last == null || isMobile || !await Directory(last).exists()) return;
    // Kullanıcı bu arada kendisi bir şey açmış olabilir.
    if (mounted && !library.isOpen && editor.photo == null) {
      await _openFolder(last, quiet: true);
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    library.dispose();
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

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // ---- Açma ----

  Future<void> _pickFolder() async {
    if (editor.busy != null || library.progress != null) return;
    final dir = await getDirectoryPath(
      initialDirectory: library.folder ?? prefs.lastFolder,
    );
    if (dir != null) await _openFolder(dir);
  }

  Future<void> _openFolder(String dir, {bool quiet = false}) async {
    try {
      await editor.leave();
      await library.openFolder(dir);
    } on FileSystemException catch (e) {
      if (!quiet) _say('Klasör açılamadı: ${e.osError?.message ?? e.message}');
      return;
    }
    prefs.lastFolder = dir;
    unawaited(prefs.save());
    if (mounted) setState(() => _browsing = true);
  }

  Future<void> _pickFiles() async {
    if (editor.busy != null || library.progress != null) return;
    const exts = [...rawExtensions, ...standardExtensions];
    final files = await openFiles(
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
    if (files.isEmpty) return;
    if (files.length == 1 && !isMobile) return _openFile(files.single.path);
    await library.openFiles([for (final f in files) f.path]);
    if (files.length == 1) return _edit(files.single.path);
    if (mounted) setState(() => _browsing = true);
  }

  /// Tek dosya: düzenleyicide açılır, klasöründekiler alttaki şeritte görünür.
  Future<void> _openFile(String path) async {
    final file = p.absolute(path), dir = p.dirname(file);
    unawaited(() async {
      if (library.folder == dir) return;
      try {
        await library.openFolder(dir);
      } on FileSystemException {
        // Klasörü okuma izni yok (macOS); yalnızca bu dosya görünsün.
        await library.openFiles([file]);
      }
    }());
    await _edit(file);
  }

  Future<void> _edit(String path) async {
    if (editor.busy != null) return;
    setState(() => _browsing = false);
    if (editor.photo != null && p.equals(editor.photo!.path, path)) return;
    await editor.open(path);
    if (editor.photo == null && library.isOpen && mounted) {
      setState(() => _browsing = true);
    }
  }

  void _step(int by) {
    final path = editor.photo?.path;
    if (path == null || editor.busy != null || editor.cropping) return;
    final e = library.neighbour(path, by);
    if (e != null) unawaited(_edit(e.path));
  }

  void _browse() {
    if (!library.isOpen || editor.busy != null) return;
    _endMode();
    unawaited(editor.leave());
    final path = editor.photo?.path;
    final e = path == null ? null : library.find(path);
    setState(() => _browsing = true);
    if (e != null && library.visible.contains(e)) {
      library.select(e);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _grid.currentState?.reveal(e),
      );
    }
  }

  // ---- Yıldız ve toplu işler ----

  /// Galeride seçilenler, düzenleyicide açık fotoğraf.
  List<Entry> get _targets => _browsing
      ? library.selected.toList()
      : [?library.find(editor.photo?.path ?? '')];

  void _rate(int rating) {
    final t = _targets;
    if (t.isNotEmpty) unawaited(library.rate(t, rating));
  }

  Future<void> _applyToSelected(
    String done,
    Settings Function(Settings) change,
  ) async {
    final t = _targets;
    if (t.isEmpty) return;
    final undo = await library.apply(t, change);
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${undo.length} fotoğraf: $done'),
        persist: false,
        action: SnackBarAction(
          label: 'Geri al',
          onPressed: () => library.undo(undo),
        ),
      ),
    );
  }

  Future<ExportOptions?> _exportOptions(int count) async {
    final o = await askExport(context, prefs.export, count: count);
    if (o != null) {
      prefs.export = o;
      unawaited(prefs.save());
    }
    return o;
  }

  Future<void> _exportSelected() async {
    final list = library.selected.isEmpty
        ? library.visible
        : library.visible.where(library.selected.contains).toList();
    if (list.isEmpty || library.progress != null) return;
    final options = await _exportOptions(list.length);
    if (options == null) return;
    final dir = isMobile
        ? (await getTemporaryDirectory()).path
        : await getDirectoryPath(
            initialDirectory: library.folder,
            confirmButtonText: 'Buraya kaydet',
          );
    if (dir == null) return;
    await editor.flush();
    final r = await library.exportAll(
      list,
      dir,
      options,
      onFile: !isMobile
          ? null
          : (path) async {
              try {
                await Gal.putImage(path);
              } finally {
                await File(path).delete();
              }
            },
    );
    final where = isMobile ? 'galeriye' : dir;
    _say(
      [
        '${r.saved} fotoğraf kaydedildi: $where',
        if (r.cancelled) 'Gerisi iptal edildi.',
        if (r.failed.isNotEmpty) 'Kaydedilemeyen: ${r.failed.join(', ')}',
      ].join('\n'),
    );
  }

  Future<void> _export() async {
    if (_browsing) return _exportSelected();
    final photo = editor.photo;
    if (photo == null || editor.busy != null) return;
    final options = await _exportOptions(1);
    if (options == null) return;
    final name = '${p.basenameWithoutExtension(photo.path)}-darkroom.jpg';
    if (isMobile) {
      final tmp = p.join((await getTemporaryDirectory()).path, name);
      if (!await editor.export(tmp, options)) return;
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
    if (await editor.export(path, options)) _say('Kaydedildi: $path');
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
    if (editor.busy != null || library.progress != null) return;
    await editor.leave();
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
    if (!editor.ready || _browsing) return;
    editor.copySettings();
    _say('Ayarlar kopyalandı');
  }

  void _paste() {
    if (!editor.canPaste) return;
    _browsing
        ? unawaited(_applyToSelected('ayarlar yapıştırıldı', editor.withCopied))
        : editor.pasteSettings();
  }

  void _endMode() => editor
    ..cropping = false
    ..masking = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([editor, library, presets]),
    // Android'in geri tuşu düzenleyiciden galeriye döner.
    builder: (context, _) => PopScope(
      canPop: _browsing || !library.isOpen,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _browse();
      },
      child: _page(context),
    ),
  );

  Widget _page(BuildContext context) => CallbackShortcuts(
    bindings: {
      for (final meta in [true, false]) ...{
        for (final (key, shift, action) in [
          (LogicalKeyboardKey.keyO, false, _pickFiles),
          (LogicalKeyboardKey.keyO, true, _pickFolder),
          (LogicalKeyboardKey.keyE, false, _export),
          (LogicalKeyboardKey.keyV, true, _paste),
          if (_browsing)
            (LogicalKeyboardKey.keyA, false, library.selectAll)
          else ...[
            (LogicalKeyboardKey.keyZ, false, editor.undo),
            (LogicalKeyboardKey.keyZ, true, editor.redo),
            (LogicalKeyboardKey.keyY, false, editor.redo),
            (LogicalKeyboardKey.keyC, true, _copy),
          ],
        ])
          SingleActivator(key, meta: meta, control: !meta, shift: shift):
              action,
      },
      for (final (i, (a, b)) in const [
        (LogicalKeyboardKey.digit0, LogicalKeyboardKey.numpad0),
        (LogicalKeyboardKey.digit1, LogicalKeyboardKey.numpad1),
        (LogicalKeyboardKey.digit2, LogicalKeyboardKey.numpad2),
        (LogicalKeyboardKey.digit3, LogicalKeyboardKey.numpad3),
        (LogicalKeyboardKey.digit4, LogicalKeyboardKey.numpad4),
        (LogicalKeyboardKey.digit5, LogicalKeyboardKey.numpad5),
      ].indexed) ...{
        SingleActivator(a): () => _rate(i),
        SingleActivator(b): () => _rate(i),
      },
      const SingleActivator(LogicalKeyboardKey.keyX): () => _rate(-1),
      if (_browsing) ...{
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _grid.currentState?.move(-1, 0),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _grid.currentState?.move(1, 0),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _grid.currentState?.move(0, -1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _grid.currentState?.move(0, 1),
        const SingleActivator(LogicalKeyboardKey.escape):
            library.clearSelection,
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (_targets.firstOrNull case final e?) unawaited(_edit(e.path));
        },
      } else ...{
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.keyG): _browse,
        const SingleActivator(LogicalKeyboardKey.keyR): () =>
            editor.cropping = !editor.cropping,
        const SingleActivator(LogicalKeyboardKey.keyM): () =>
            editor.masking = !editor.masking,
        const SingleActivator(LogicalKeyboardKey.escape):
            editor.cropping || editor.masking ? _endMode : _browse,
        if (editor.cropping || editor.masking)
          const SingleActivator(LogicalKeyboardKey.enter): _endMode,
      },
    },
    child: Focus(
      autofocus: true,
      child: Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) {
              final wide = box.maxWidth > 720;
              final updates = ListenableBuilder(
                listenable: updater,
                builder: (_, _) => _updateBar(),
              );
              if (_browsing) {
                return Column(
                  children: [
                    _galleryBar(wide),
                    updates,
                    Expanded(
                      child: Gallery(
                        key: _grid,
                        library: library,
                        onOpen: (e) => _edit(e.path),
                      ),
                    ),
                    if (library.progress case final j?)
                      _progress(j)
                    else if (library.selected.isNotEmpty)
                      _selectionBar(),
                  ],
                );
              }
              final view = Expanded(
                child: Column(
                  children: [
                    _toolbar(),
                    updates,
                    Expanded(child: _viewer()),
                    if (wide &&
                        library.total > 1 &&
                        !editor.cropping &&
                        editor.photo != null)
                      Filmstrip(
                        library: library,
                        current: editor.photo!.path,
                        onOpen: (e) => _edit(e.path),
                      ),
                  ],
                ),
              );
              if (editor.photo == null) return Row(children: [view]);
              final panel = Material(
                color: Theme.of(context).colorScheme.surface,
                child: editor.cropping
                    ? CropPanel(editor: editor)
                    : editor.masking
                    ? MaskPanel(editor: editor)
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

  Widget _galleryBar(bool wide) {
    final n = library.visible.length;
    return IconButtonTheme(
      data: const IconButtonThemeData(
        style: ButtonStyle(visualDensity: VisualDensity.compact),
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            _openMenu(),
            Expanded(
              child: Text(
                '${library.folder == null ? 'Seçilenler' : p.basename(library.folder!)}'
                '  ·  ${n == library.total ? '$n' : '$n / ${library.total}'}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
            PopupMenuButton<int>(
              tooltip: 'Yıldıza göre süz',
              initialValue: library.minRating,
              onSelected: (v) => library.minRating = v,
              icon: Icon(
                library.minRating == 0
                    ? Icons.filter_alt_outlined
                    : Icons.filter_alt,
                color: library.minRating == 0
                    ? null
                    : Theme.of(context).colorScheme.primary,
              ),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 0, child: Text('Elenenler dışında')),
                for (var i = 1; i <= 5; i++)
                  PopupMenuItem(
                    value: i,
                    child: Row(
                      children: [
                        Stars(rating: i, size: 18),
                        if (i < 5) const Text('  ve üstü'),
                      ],
                    ),
                  ),
                const PopupMenuItem(
                  value: -1,
                  child: Text('Yalnızca elenenler'),
                ),
              ],
            ),
            PopupMenuButton<SortBy>(
              tooltip: 'Sırala',
              initialValue: library.sort,
              onSelected: (v) => library.sort = v,
              icon: const Icon(Icons.sort),
              itemBuilder: (_) => const [
                PopupMenuItem(value: SortBy.name, child: Text('Ada göre')),
                PopupMenuItem(value: SortBy.date, child: Text('Tarihe göre')),
              ],
            ),
            IconButton(
              tooltip: library.selected.isEmpty
                  ? 'Hepsini kaydet (Ctrl+E)'
                  : 'Seçilenleri kaydet (Ctrl+E)',
              onPressed: n > 0 && library.progress == null
                  ? _exportSelected
                  : null,
              icon: const Icon(Icons.save_alt),
            ),
            PopupMenuButton<void>(
              tooltip: 'Diğer',
              itemBuilder: (_) => [
                PopupMenuItem(
                  onTap: library.selectAll,
                  child: const Text('Tümünü seç (Ctrl+A)'),
                ),
                if (library.folder != null)
                  PopupMenuItem(
                    onTap: () => _openFolder(library.folder!),
                    child: const Text('Klasörü yenile'),
                  ),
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

  Widget _openMenu() => isMobile
      ? IconButton(
          tooltip: 'Fotoğraf aç',
          onPressed: editor.busy == null ? _pickFiles : null,
          icon: const Icon(Icons.folder_open),
        )
      : PopupMenuButton<void>(
          tooltip: 'Aç',
          enabled: editor.busy == null && library.progress == null,
          icon: const Icon(Icons.folder_open),
          itemBuilder: (_) => [
            PopupMenuItem(
              onTap: _pickFolder,
              child: const Text('Klasör aç (Ctrl+Shift+O)'),
            ),
            PopupMenuItem(
              onTap: _pickFiles,
              child: const Text('Fotoğraf aç (Ctrl+O)'),
            ),
          ],
        );

  Widget _bar(Widget child) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: child,
    ),
  );

  Widget _progress(Progress j) => _bar(
    Row(
      children: [
        Text('${j.done + 1} / ${j.total}'),
        const SizedBox(width: 12),
        Expanded(child: LinearProgressIndicator(value: j.done / j.total)),
        const SizedBox(width: 12),
        TextButton(onPressed: library.cancel, child: const Text('İptal')),
      ],
    ),
  );

  Widget _selectionBar() {
    final list = library.selected;
    final first = list.first.rating;
    return _bar(
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('${list.length} seçili'),
          Stars(
            rating: list.every((e) => e.rating == first) ? first : 0,
            size: 20,
            onRate: _rate,
          ),
          PopupMenuButton<Preset>(
            tooltip: 'Seçilenlere hazır görünüm uygula',
            onSelected: (v) => _applyToSelected(
              '"${v.name}" uygulandı',
              (old) => Editor.withPreset(old, v.settings),
            ),
            itemBuilder: (_) => [
              for (final e in [...builtInPresets, ...presets.items])
                PopupMenuItem(value: e, child: Text(e.name)),
            ],
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.auto_awesome, size: 18),
                  SizedBox(width: 6),
                  Text('Görünüm'),
                ],
              ),
            ),
          ),
          TextButton(
            onPressed: editor.canPaste ? _paste : null,
            child: const Text('Ayarları yapıştır'),
          ),
          TextButton(
            onPressed: list.any((e) => e.edited)
                ? () => _applyToSelected('ayarlar sıfırlandı', (_) => {})
                : null,
            child: const Text('Sıfırla'),
          ),
          TextButton(
            onPressed: library.clearSelection,
            child: const Text('Seçimi kaldır'),
          ),
        ],
      ),
    );
  }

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
            if (library.isOpen)
              IconButton(
                tooltip: 'Galeri (G)',
                onPressed: editor.busy == null ? _browse : null,
                icon: const Icon(Icons.grid_view),
              )
            else
              _openMenu(),
            Expanded(
              child: Text(
                editor.photo == null
                    ? 'Kanko DarkRoom'
                    : p.basename(editor.photo!.path),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (library.find(editor.photo?.path ?? '') case final e?
                when MediaQuery.sizeOf(context).width > 1000)
              Stars(rating: e.rating, size: 18, onRate: _rate),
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
              tooltip: 'Maskeler (M)',
              isSelected: editor.masking,
              onPressed: ready ? () => editor.masking = !editor.masking : null,
              icon: const Icon(Icons.brush_outlined),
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
                  onTap: _paste,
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isMobile) ...[
                FilledButton.icon(
                  onPressed: _pickFolder,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Klasör aç'),
                ),
                const SizedBox(height: 12),
              ],
              OutlinedButton.icon(
                onPressed: _pickFiles,
                icon: const Icon(Icons.photo_outlined),
                label: const Text('Fotoğraf aç'),
              ),
            ],
          ),
        ),
      // Açılırken bekletmemek için küçük resmi hemen göster.
      if (library.find(editor.opening ?? '')?.thumb case final f?)
        ColoredBox(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: Image.file(f, fit: BoxFit.contain, gaplessPlayback: true),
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
