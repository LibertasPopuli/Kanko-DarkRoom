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
import 'heal.dart';
import 'l10n.dart';
import 'library.dart';
import 'panel.dart';
import 'photo_view.dart';
import 'prefs.dart';
import 'presets.dart';
import 'settings_page.dart';
import 'shortcuts.dart';
import 'store.dart';
import 'updater.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = Prefs();
  await prefs.load(
    installed: Platform.isWindows
        ? File(p.join(p.dirname(Platform.resolvedExecutable), 'language.txt'))
        : null,
  );
  runApp(NegatifApp(prefs: prefs, initial: args.firstOrNull));
}

class NegatifApp extends StatelessWidget {
  const NegatifApp({super.key, required this.prefs, this.initial});
  final Prefs prefs;

  /// Komut satırından verilen fotoğraf ("birlikte aç" için).
  final String? initial;

  static const _accent = Color(0xFFE8A04A);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: prefs,
    builder: (context, _) => MaterialApp(
      title: 'Kanko DarkRoom',
      debugShowCheckedModeBanner: false,
      locale: Locale(language),
      supportedLocales: [for (final l in languages.keys) Locale(l)],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        colorScheme: const ColorScheme.dark(
          primary: _accent,
          onPrimary: Color(0xFF1B1409),
          secondaryContainer: Color(0xFF3A2C1B),
          onSecondaryContainer: Color(0xFFFFDDB0),
          surface: Color(0xFF1B1B1B),
          outline: Color(0xFF4A4A4A),
          outlineVariant: Color(0xFF3A3A3A),
        ),
        // Renk algısını etkilememesi için nötr gri.
        scaffoldBackgroundColor: const Color(0xFF131313),
        sliderTheme: const SliderThemeData(
          trackHeight: 3,
          thumbColor: Color(0xFFF2F0ED),
          activeTrackColor: _accent,
          inactiveTrackColor: Color(0xFF3B3B3B),
          thumbShape: RoundSliderThumbShape(enabledThumbRadius: 7.5),
          overlayShape: RoundSliderOverlayShape(overlayRadius: 15),
        ),
        iconButtonTheme: const IconButtonThemeData(
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            iconSize: WidgetStatePropertyAll(22),
          ),
        ),
      ),
      home: EditorPage(prefs: prefs, initial: initial),
    ),
  );
}

class EditorPage extends StatefulWidget {
  const EditorPage({super.key, required this.prefs, this.initial});
  final Prefs prefs;
  final String? initial;
  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final _store = EditStore();
  late final library = Library(_store);
  late final editor = Editor(store: _store, onLeave: library.updateThumb);
  Prefs get prefs => widget.prefs;
  KeyMap get keys => prefs.shortcuts;
  final _focus = FocusNode();
  final _grid = GlobalKey<GalleryState>();

  /// Kırpma ve maske dışındaki son araç; o ikisini [editor] bilir.
  Tool _tool = Tool.light;
  Sub? _sub;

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
    _focus.dispose();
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
      if (!quiet) {
        _say(
          tr('Klasör açılamadı: {e}', {'e': e.osError?.message ?? e.message}),
        );
      }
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
            label: tr('Fotoğraflar'),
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
        content: Text('$done (${undo.length})'),
        persist: false,
        action: SnackBarAction(
          label: tr('Geri al'),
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
            confirmButtonText: tr('Buraya kaydet'),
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
    final where = isMobile ? tr('galeri') : dir;
    _say(
      [
        tr('Kaydedilen fotoğraf: {n} ({yer})', {'n': r.saved, 'yer': where}),
        if (r.cancelled) tr('Gerisi iptal edildi.'),
        if (r.failed.isNotEmpty)
          tr('Kaydedilemeyen: {ad}', {'ad': r.failed.join(', ')}),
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
        _say(tr('Galeriye kaydedildi'));
      } on GalException catch (e) {
        _say(tr('Galeriye kaydedilemedi: {e}', {'e': e.type.message}));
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
    if (await editor.export(path, options)) {
      _say(tr('Kaydedildi: {yer}', {'yer': path}));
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
    _say(tr('Güncelleme başlatılamadı'));
  }

  Widget _updateBar() {
    final (text, action) = switch (updater.status) {
      UpdateStatus.ready => (
        tr('Sürüm {n} hazır. Uygulamayı kapatınca kurulacak.', {
          'n': updater.latest ?? '',
        }),
        tr('Şimdi yeniden başlat'),
      ),
      UpdateStatus.available => (
        tr('Yeni sürüm var: {n}', {'n': updater.latest ?? ''}),
        tr('İndirme sayfası'),
      ),
      UpdateStatus.downloading => (tr('Güncelleme indiriliyor…'), null),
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
    _say(tr('Ayarlar kopyalandı'));
  }

  void _paste() {
    if (!editor.canPaste) return;
    _browsing
        ? unawaited(
            _applyToSelected(tr('Ayarlar yapıştırıldı'), editor.withCopied),
          )
        : editor.pasteSettings();
  }

  void _endMode() => editor
    ..cropping = false
    ..healing = false
    ..masking = false;

  // ---- Araçlar ----

  Tool get _active => editor.cropping
      ? Tool.crop
      : editor.healing
      ? Tool.heal
      : editor.masking
      ? Tool.mask
      : _tool;

  void _select(Tool t) {
    if (!editor.ready) return;
    // Değişen panelle birlikte odak kaybolmasın, kısayollar çalışsın.
    _focus.requestFocus();
    setState(() => _sub = null);
    switch (t) {
      case Tool.crop:
        editor.cropping = true;
      case Tool.heal:
        editor.healing = true;
      case Tool.mask:
        editor.masking = true;
      default:
        _endMode();
        setState(() => _tool = t);
    }
  }

  bool get _inMode => editor.cropping || editor.healing || editor.masking;

  /// Kısayol: kırpma, leke ve maske aynı tuşla kapanır.
  void _toggleTool(Tool t) =>
      _active == t && (t == Tool.crop || t == Tool.heal || t == Tool.mask)
      ? _endMode()
      : _select(t);

  void _compare() {
    if (editor.ready && !editor.cropping) {
      editor.showOriginal = !editor.showOriginal;
    }
  }

  void _openSettings() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SettingsPage(
        prefs: prefs,
        updater: updater,
        editor: editor,
        onUpdate: _applyUpdate,
      ),
    ),
  );

  void _run(Act a) => switch (a) {
    Act.openFolder => isMobile ? null : _pickFolder(),
    Act.openFiles => _pickFiles(),
    Act.save => _export(),
    Act.copy => _copy(),
    Act.paste => _paste(),
    Act.reject => _rate(-1),
    Act.selectAll => library.selectAll(),
    Act.undo => editor.undo(),
    Act.redo => editor.redo(),
    Act.gallery => _browse(),
    Act.compare => _compare(),
    Act.strip => prefs.strip = !prefs.strip,
    _ => _toggleTool(Tool.values.firstWhere((t) => t.act == a)),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([editor, library, presets, prefs]),
    // Android'in geri tuşu düzenleyiciden galeriye döner.
    builder: (context, _) => PopScope(
      canPop: _browsing || !library.isOpen,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _browse();
      },
      child: _page(context),
    ),
  );

  Map<ShortcutActivator, VoidCallback> get _bindings => {
    // Yaygın ikinci tuş; kullanıcı başka işe atadıysa aşağıda ezilir.
    if (!_browsing)
      const Combo(
        LogicalKeyboardKey.keyZ,
        ctrl: true,
        shift: true,
      ).activator(repeat: true): editor.redo,
    for (final a in Act.values)
      if (a.scope != (_browsing ? Scope.editor : Scope.gallery))
        if (keys[a] case final c?)
          c.activator(repeat: a == Act.undo || a == Act.redo): () => _run(a),
    for (final (i, both) in ratingKeys.indexed)
      for (final k in both) SingleActivator(k): () => _rate(i),
    if (_browsing) ...{
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          _grid.currentState?.move(-1, 0),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          _grid.currentState?.move(1, 0),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _grid.currentState?.move(0, -1),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _grid.currentState?.move(0, 1),
      const SingleActivator(LogicalKeyboardKey.escape): library.clearSelection,
      const SingleActivator(LogicalKeyboardKey.enter): () {
        if (_targets.firstOrNull case final e?) unawaited(_edit(e.path));
      },
    } else ...{
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
      const SingleActivator(LogicalKeyboardKey.escape): _inMode
          ? _endMode
          : _browse,
      if (editor.heal != null)
        const SingleActivator(LogicalKeyboardKey.delete): editor.removeHeal,
      if (_inMode) const SingleActivator(LogicalKeyboardKey.enter): _endMode,
    },
  };

  Widget _page(BuildContext context) => CallbackShortcuts(
    bindings: _bindings,
    child: Focus(
      focusNode: _focus,
      autofocus: true,
      child: Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) => _browsing
                ? _galleryPage(box.maxWidth >= 600)
                : _editorPage(box),
          ),
        ),
      ),
    ),
  );

  Widget _updates() =>
      ListenableBuilder(listenable: updater, builder: (_, _) => _updateBar());

  Widget _galleryPage(bool roomy) => Column(
    children: [
      _galleryBar(roomy),
      _updates(),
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

  /// Yatayda araçlar sağda; dikeyde fotoğrafın altında.
  Widget _editorPage(BoxConstraints box) {
    final side = box.maxWidth > box.maxHeight;
    final roomy = box.maxWidth >= 600;
    final photo = editor.photo;
    final view = Expanded(
      child: Column(
        children: [
          _toolbar(side ? box.maxWidth >= 900 : roomy),
          _updates(),
          Expanded(child: _viewer()),
          if (prefs.strip &&
              roomy &&
              box.maxHeight >= 500 &&
              library.total > 1 &&
              !editor.cropping &&
              photo != null)
            Filmstrip(
              library: library,
              current: photo.path,
              onOpen: (e) => _edit(e.path),
            ),
        ],
      ),
    );
    if (photo == null) return Row(children: [view]);
    final surface = Theme.of(context).colorScheme.surface;
    final tools = Material(
      color: surface,
      child: ToolBarStrip(
        editor: editor,
        shortcuts: keys,
        selected: _active,
        onSelect: _select,
        axis: side ? Axis.vertical : Axis.horizontal,
        labels: !side || box.maxHeight >= 620,
      ),
    );
    final panel = Material(
      color: surface,
      child: switch (_active) {
        Tool.crop => CropPanel(editor: editor),
        Tool.heal => HealPanel(editor: editor),
        Tool.mask => MaskPanel(editor: editor),
        _ => Panel(
          editor: editor,
          presets: presets,
          tool: _active,
          sub: _sub,
          onSub: (s) {
            _focus.requestFocus();
            setState(() => _sub = s);
          },
          histogram: prefs.histogram,
          below: !side,
          columns: !side && roomy ? 2 : 1,
        ),
      },
    );
    if (side) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          view,
          SizedBox(width: box.maxWidth < 900 ? 260 : 300, child: panel),
          tools,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        view,
        if (roomy) tools,
        SizedBox(
          height: roomy
              ? (box.maxHeight * 0.3).clamp(200, 330)
              : (box.maxHeight * 0.36).clamp(160, 320),
          child: panel,
        ),
        if (!roomy) tools,
      ],
    );
  }

  Widget _title(String text) => Expanded(
    child: Text(
      text,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(color: Colors.white60),
    ),
  );

  Widget _saveButton(String tip, VoidCallback? onPressed) => Padding(
    padding: const EdgeInsets.only(left: 8),
    child: Tooltip(
      message: tip,
      child: FilledButton(
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 18),
        ),
        onPressed: onPressed,
        child: Text(tr('Kaydet')),
      ),
    ),
  );

  PopupMenuItem<void> _item(
    String label,
    VoidCallback onTap, {
    bool enabled = true,
    Act? act,
  }) => PopupMenuItem(
    enabled: enabled,
    onTap: onTap,
    child: Row(
      children: [
        Expanded(child: Text(label)),
        if (act != null && keys[act] != null && !isMobile)
          Padding(
            padding: const EdgeInsets.only(left: 24),
            child: Text(
              '${keys[act]}',
              style: const TextStyle(fontSize: 12, color: Colors.white38),
            ),
          ),
      ],
    ),
  );

  Widget _settingsButton() => IconButton(
    tooltip: tr('Ayarlar'),
    onPressed: _openSettings,
    icon: const Icon(Icons.settings_outlined),
  );

  Widget _galleryBar(bool roomy) {
    final n = library.visible.length;
    final name = library.folder == null
        ? tr('Seçilenler')
        : p.basename(library.folder!);
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          _openMenu(),
          const SizedBox(width: 8),
          _title(
            '$name  ·  ${n == library.total ? n : '$n / ${library.total}'}',
          ),
          PopupMenuButton<int>(
            tooltip: tr('Yıldıza göre süz'),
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
              PopupMenuItem(value: 0, child: Text(tr('Elenenler dışında'))),
              for (var i = 1; i <= 5; i++)
                PopupMenuItem(
                  value: i,
                  child: Row(
                    children: [
                      Stars(rating: i, size: 18),
                      if (i < 5) Text('  ${tr('ve üstü')}'),
                    ],
                  ),
                ),
              PopupMenuItem(value: -1, child: Text(tr('Yalnızca elenenler'))),
            ],
          ),
          PopupMenuButton<SortBy>(
            tooltip: tr('Sırala'),
            initialValue: library.sort,
            onSelected: (v) => library.sort = v,
            icon: const Icon(Icons.sort),
            itemBuilder: (_) => [
              PopupMenuItem(value: SortBy.name, child: Text(tr('Ada göre'))),
              PopupMenuItem(value: SortBy.date, child: Text(tr('Tarihe göre'))),
            ],
          ),
          if (roomy) _settingsButton(),
          PopupMenuButton<void>(
            tooltip: tr('Diğer'),
            itemBuilder: (_) => [
              _item(tr('Tümünü seç'), library.selectAll, act: Act.selectAll),
              if (library.folder != null)
                _item(tr('Klasörü yenile'), () => _openFolder(library.folder!)),
              if (!roomy) _item(tr('Ayarlar'), _openSettings),
            ],
          ),
          _saveButton(
            library.selected.isEmpty
                ? '${tr('Hepsini kaydet')}${_hint(Act.save)}'
                : '${tr('Seçilenleri kaydet')}${_hint(Act.save)}',
            n > 0 && library.progress == null ? _exportSelected : null,
          ),
        ],
      ),
    );
  }

  String _hint(Act a) => keys[a] == null ? '' : ' (${keys[a]})';

  Widget _openMenu() => isMobile
      ? IconButton(
          tooltip: tr('Fotoğraf aç'),
          onPressed: editor.busy == null ? _pickFiles : null,
          icon: const Icon(Icons.folder_open),
        )
      : PopupMenuButton<void>(
          tooltip: tr('Aç'),
          enabled: editor.busy == null && library.progress == null,
          icon: const Icon(Icons.folder_open),
          itemBuilder: (_) => [
            _item(tr('Klasör aç'), _pickFolder, act: Act.openFolder),
            _item(tr('Fotoğraf aç'), _pickFiles, act: Act.openFiles),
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
        TextButton(onPressed: library.cancel, child: Text(tr('İptal'))),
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
          Text(tr('{n} seçili', {'n': list.length})),
          Stars(
            rating: list.every((e) => e.rating == first) ? first : 0,
            size: 20,
            onRate: _rate,
          ),
          PopupMenuButton<Preset>(
            tooltip: tr('Seçilenlere hazır görünüm uygula'),
            onSelected: (v) => _applyToSelected(
              tr('Görünüm uygulandı: {ad}', {'ad': v.name}),
              (old) => Editor.withPreset(old, v.settings),
            ),
            itemBuilder: (_) => [
              for (final e in [
                for (final b in builtInPresets)
                  (name: tr(b.name), settings: b.settings),
                ...presets.items,
              ])
                PopupMenuItem(value: e, child: Text(e.name)),
            ],
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.photo_filter, size: 18),
                  const SizedBox(width: 6),
                  Text(tr('Görünüm')),
                ],
              ),
            ),
          ),
          TextButton(
            onPressed: editor.canPaste ? _paste : null,
            child: Text(tr('Ayarları yapıştır')),
          ),
          TextButton(
            onPressed: list.any((e) => e.edited)
                ? () => _applyToSelected(tr('Ayarlar sıfırlandı'), (_) => {})
                : null,
            child: Text(tr('Sıfırla')),
          ),
          TextButton(
            onPressed: library.clearSelection,
            child: Text(tr('Seçimi kaldır')),
          ),
        ],
      ),
    );
  }

  /// [roomy] değilse az kullanılan düğmeler "Diğer" menüsüne iner.
  Widget _toolbar(bool roomy) {
    final ready = editor.ready;
    final entry = library.find(editor.photo?.path ?? '');
    return Padding(
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          if (library.isOpen)
            IconButton(
              tooltip: keys.tip(Act.gallery),
              onPressed: editor.busy == null ? _browse : null,
              icon: const Icon(Icons.grid_view),
            )
          else
            _openMenu(),
          const SizedBox(width: 8),
          _title(
            editor.photo == null
                ? 'Kanko DarkRoom'
                : p.basename(editor.photo!.path),
          ),
          if (entry != null && entry.rating != 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Stars(rating: entry.rating),
            ),
          IconButton(
            tooltip: keys.tip(Act.undo),
            onPressed: ready && editor.canUndo ? editor.undo : null,
            icon: const Icon(Icons.undo),
          ),
          if (roomy)
            IconButton(
              tooltip: keys.tip(Act.redo),
              onPressed: ready && editor.canRedo ? editor.redo : null,
              icon: const Icon(Icons.redo),
            ),
          IconButton(
            tooltip: keys.tip(Act.compare),
            isSelected: editor.showOriginal,
            onPressed: ready && !editor.cropping ? _compare : null,
            icon: const Icon(Icons.compare),
          ),
          if (roomy) _settingsButton(),
          PopupMenuButton<void>(
            tooltip: tr('Diğer'),
            itemBuilder: (context) => [
              if (entry != null)
                PopupMenuItem(
                  enabled: false,
                  child: Stars(
                    rating: entry.rating,
                    size: 20,
                    onRate: (v) {
                      Navigator.pop(context);
                      _rate(v);
                    },
                  ),
                ),
              if (!roomy)
                _item(
                  tr('Yinele'),
                  editor.redo,
                  enabled: ready && editor.canRedo,
                  act: Act.redo,
                ),
              _item(
                tr('Ayarları kopyala'),
                _copy,
                enabled: ready,
                act: Act.copy,
              ),
              _item(
                tr('Ayarları yapıştır'),
                _paste,
                enabled: ready && editor.canPaste,
                act: Act.paste,
              ),
              _item(
                tr('Tüm ayarları sıfırla'),
                editor.resetAll,
                enabled: ready && editor.edited,
              ),
              _item(
                tr('Fotoğraf bilgisi'),
                () => showDialog<void>(
                  context: this.context,
                  builder: (_) => InfoDialog(editor: editor),
                ),
                enabled: ready,
              ),
              if (!roomy) _item(tr('Ayarlar'), _openSettings),
            ],
          ),
          _saveButton(
            '${tr('JPEG olarak kaydet')}${_hint(Act.save)}',
            ready ? _export : null,
          ),
        ],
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
                  label: Text(tr('Klasör aç')),
                ),
                const SizedBox(height: 12),
              ],
              OutlinedButton.icon(
                onPressed: _pickFiles,
                icon: const Icon(Icons.photo_outlined),
                label: Text(tr('Fotoğraf aç')),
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
