/// GitHub Releases üzerinden güncelleme.
///
/// Windows'ta kurulu sürüm yeni kurulum dosyasını arka planda indirir, özetini
/// doğrular ve uygulama kapanınca kurar. Diğer sistemlerde yalnızca haber verir.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum UpdateStatus {
  idle,
  checking,
  upToDate,

  /// Yeni sürüm var ama kullanıcının elle indirmesi gerekiyor.
  available,
  downloading,

  /// Kurulum dosyası indi ve doğrulandı.
  ready,
  failed,
}

/// `a`, `b`'den yeni mi? "v" öneki ve "+derleme" kısmı yok sayılır.
bool isNewer(String a, String b) {
  List<int> parse(String v) => v
      .replaceFirst('v', '')
      .split(RegExp('[+-]'))
      .first
      .split('.')
      .map((x) => int.tryParse(x) ?? 0)
      .toList();
  final x = parse(a), y = parse(b);
  for (var i = 0; i < 3; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d > 0;
  }
  return false;
}

class Updater extends ChangeNotifier {
  Updater({Uri? feed, this.currentVersion, bool? selfUpdate, this.directory})
    : feed =
          feed ??
          Uri.https(
            'api.github.com',
            '/repos/LibertasPopuli/Kanko-DarkRoom/releases/latest',
          ),
      selfUpdate = selfUpdate ?? _installed;

  static const installerName = 'KankoDarkRoom-Setup.exe';

  final Uri feed;

  /// Testler için; normalde uygulamanın kendi sürümü okunur.
  final String? currentVersion;
  final Directory? directory;

  /// Uygulama kendini güncelleyebiliyor mu?
  final bool selfUpdate;

  /// Taşınabilir (zip) kopya kendini güncellemez; kurulumun bıraktığı
  /// kaldırma programı kurulu sürümü ayırt eder.
  static bool get _installed =>
      Platform.isWindows &&
      File(p.join(p.dirname(Platform.resolvedExecutable), 'unins000.exe'))
          .existsSync();

  UpdateStatus status = UpdateStatus.idle;
  String current = '';
  String? latest;
  Uri page = Uri.https(
    'github.com',
    '/LibertasPopuli/Kanko-DarkRoom/releases/latest',
  );
  File? _installer;
  bool _disposed = false;

  Future<void> check() async {
    if (status
        case UpdateStatus.checking ||
            UpdateStatus.downloading ||
            UpdateStatus.ready) {
      return;
    }
    _set(UpdateStatus.checking);
    final http = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'KankoDarkRoom';
    try {
      current = currentVersion ?? (await PackageInfo.fromPlatform()).version;
      final res = await (await http.getUrl(feed)).close();
      if (res.statusCode == HttpStatus.notFound) {
        // Henüz yayımlanmış sürüm yok.
        await res.drain<void>();
        return _set(UpdateStatus.upToDate);
      }
      if (res.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${res.statusCode}');
      }
      final release = jsonDecode(await utf8.decodeStream(res)) as Map;
      final tag = release['tag_name'] as String;
      if (!isNewer(tag, current)) return _set(UpdateStatus.upToDate);
      latest = tag.replaceFirst('v', '');
      page = Uri.parse(release['html_url'] as String);

      final asset = (release['assets'] as List)
          .cast<Map>()
          .where((a) => a['name'] == installerName)
          .firstOrNull;
      if (!selfUpdate || asset == null) return _set(UpdateStatus.available);
      _set(UpdateStatus.downloading);
      _installer = await _download(http, asset);
      _set(UpdateStatus.ready);
    } catch (e) {
      debugPrint('Güncelleme denetimi: $e');
      _set(UpdateStatus.failed);
    } finally {
      http.close(force: true);
    }
  }

  Future<File> _download(HttpClient http, Map asset) async {
    final digest = asset['digest'] as String?;
    if (digest == null || !digest.startsWith('sha256:')) {
      throw const FormatException('Kurulum dosyasının özeti yok');
    }
    final dir = directory ?? await getTemporaryDirectory();
    final file = File(p.join(dir.path, 'KankoDarkRoom-$latest-Setup.exe'));
    final url = Uri.parse(asset['browser_download_url'] as String);
    final res = await (await http.getUrl(url)).close();
    if (res.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${res.statusCode}');
    }
    await res.pipe(file.openWrite());
    final actual = await sha256.bind(file.openRead()).first;
    if ('sha256:$actual' != digest) {
      await file.delete();
      throw const FormatException('İndirilen dosya doğrulanamadı');
    }
    return file;
  }

  /// Hazır güncellemenin kurulumunu başlatır. Kurulum, bu işlemin kapanmasını
  /// bekler; başlatılabildiyse uygulama hemen kapatılmalıdır.
  Future<bool> install({required bool relaunch}) async {
    final file = _installer;
    if (status != UpdateStatus.ready || file == null) return false;
    try {
      await Process.start(file.path, [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        if (relaunch) '/RELAUNCH=1',
      ], mode: ProcessStartMode.detached);
      return true;
    } catch (e) {
      debugPrint('Kurulum başlatılamadı: $e');
      return false;
    }
  }

  void _set(UpdateStatus s) {
    status = s;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
