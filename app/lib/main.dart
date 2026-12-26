import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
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
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    editor.addListener(_showError);
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        // Hazır güncelleme, uygulama kapanırken sessizce kurulur.
        await updater.install(relaunch: false);
        return AppExitResponse.exit;
      },
    );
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
    if (editor.edited) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Yeniden başlatılsın mı?'),
          content: const Text(
            'Açık fotoğraftaki ayarlar kaybolur. İstersen önce JPEG olarak '
            'kaydet; güncelleme uygulamayı kapattığında da kurulur.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Vazgeç'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Yeniden başlat'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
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

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      for (final meta in [true, false]) ...{
        SingleActivator(LogicalKeyboardKey.keyO, meta: meta, control: !meta):
            _open,
        SingleActivator(LogicalKeyboardKey.keyE, meta: meta, control: !meta):
            _export,
      },
    },
    child: Focus(
      autofocus: true,
      child: ListenableBuilder(
        listenable: editor,
        builder: (context, _) => Scaffold(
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
                  child: Panel(editor: editor),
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
    ),
  );

  Widget _toolbar() {
    final ready = editor.photo != null && editor.busy == null;
    return Padding(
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
            tooltip: 'Önce / sonra',
            isSelected: editor.showOriginal,
            onPressed: ready
                ? () => editor.showOriginal = !editor.showOriginal
                : null,
            icon: const Icon(Icons.compare),
          ),
          IconButton(
            tooltip: 'Tüm ayarları sıfırla',
            onPressed: ready && editor.edited ? editor.resetAll : null,
            icon: const Icon(Icons.restart_alt),
          ),
          IconButton(
            tooltip: 'JPEG olarak kaydet',
            onPressed: ready ? _export : null,
            icon: const Icon(Icons.save_alt),
          ),
          // iOS'ta güncelleme yalnızca App Store'dan gelir.
          if (!Platform.isIOS)
            PopupMenuButton<void>(
              tooltip: 'Diğer',
              itemBuilder: (_) => [
                PopupMenuItem(
                  onTap: _checkUpdates,
                  child: const Text('Güncellemeleri denetle'),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _viewer() => Stack(
    fit: StackFit.expand,
    children: [
      if (editor.image case final img?)
        InteractiveViewer(
          maxScale: 8,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: RawImage(image: img, filterQuality: FilterQuality.medium),
          ),
        )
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

class Panel extends StatelessWidget {
  const Panel({super.key, required this.editor});
  final Editor editor;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall!
        .copyWith(color: Colors.white60);
    final i = editor.photo!.info;
    final shot = [
      if (i.iso > 0) 'ISO ${i.iso.round()}',
      if (i.shutter > 0)
        i.shutter < 0.4
            ? '1/${(1 / i.shutter).round()} sn'
            : '${i.shutter.toStringAsFixed(1)} sn',
      if (i.aperture > 0) 'f/${i.aperture.toStringAsFixed(1)}',
      if (i.focal > 0) '${i.focal.round()} mm',
    ].join('  ');
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SizedBox(
          height: 90,
          child: CustomPaint(painter: HistogramPainter(editor.histogram)),
        ),
        const SizedBox(height: 8),
        if (i.camera.isNotEmpty) Text(i.camera, style: small),
        if (shot.isNotEmpty) Text(shot, style: small),
        Text('${i.width} × ${i.height}', style: small),
        if (i.damaged)
          Text(
            'Dosya hasarlı: görüntünün bir kısmı okunamadı.',
            style: small.copyWith(color: Theme.of(context).colorScheme.error),
          ),
        for (final MapEntry(key: title, value: controls)
            in sections.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 20, bottom: 4),
            child: Text(title, style: Theme.of(context).textTheme.titleSmall),
          ),
          for (final c in controls) ControlSlider(editor: editor, control: c),
        ],
        const SizedBox(height: 16),
        Text(
          '${i.gpu}\nKare: ${editor.frameTime?.inMilliseconds ?? '–'} ms',
          style: small,
        ),
      ],
    );
  }
}

class ControlSlider extends StatelessWidget {
  const ControlSlider({super.key, required this.editor, required this.control});
  final Editor editor;
  final Control control;

  @override
  Widget build(BuildContext context) {
    final c = control;
    final v = editor.valueOf(c);
    // Sıcaklıkta eşit adım eşit renk değişimi versin diye logaritmik ölçek.
    final log = c.key == temp.key;
    double enc(double x) => log ? math.log(x) : x;
    double dec(double x) => log ? math.exp(x) : x;
    final enabled = editor.busy == null && !editor.showOriginal;
    return GestureDetector(
      // Çift tıklama varsayılana döndürür.
      onDoubleTap: enabled ? () => editor.reset(c) : null,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(c.label)),
              Text(
                '${v > 0 && !log ? '+' : ''}${v.toStringAsFixed(c.digits)}'
                '${log ? ' K' : ''}',
              ),
            ],
          ),
          Slider(
            padding: const EdgeInsets.symmetric(vertical: 8),
            min: enc(c.min),
            max: enc(c.max),
            value: enc(v.clamp(c.min, c.max)),
            semanticFormatterCallback: (x) => dec(x).toStringAsFixed(c.digits),
            onChanged: enabled ? (x) => editor.set(c, dec(x)) : null,
          ),
        ],
      ),
    );
  }
}

class HistogramPainter extends CustomPainter {
  HistogramPainter(this.data);
  final Uint32List? data;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF101010),
    );
    final d = data;
    if (d == null) return;
    // Uçlardaki yığılma (patlama) grafiğin geri kalanını ezmesin.
    var peak = 1;
    for (var i = 0; i < 768; i++) {
      if (i % 256 != 0 && i % 256 != 255) peak = math.max(peak, d[i]);
    }
    const colors = [Color(0xFFE05050), Color(0xFF50C060), Color(0xFF5080F0)];
    for (var ch = 0; ch < 3; ch++) {
      final path = Path()..moveTo(0, size.height);
      for (var i = 0; i < 256; i++) {
        final h = math.sqrt(math.min(d[ch * 256 + i] / peak, 1));
        path.lineTo(i / 255 * size.width, size.height * (1 - h));
      }
      path.lineTo(size.width, size.height);
      canvas.drawPath(
        path,
        Paint()
          ..color = colors[ch].withValues(alpha: 0.6)
          ..blendMode = BlendMode.screen,
      );
    }
  }

  @override
  bool shouldRepaint(HistogramPainter old) => old.data != data;
}
