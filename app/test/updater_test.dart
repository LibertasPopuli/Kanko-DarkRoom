import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:negatif/updater.dart';

void main() {
  test('sürüm karşılaştırma', () {
    expect(isNewer('v0.1.1', '0.1.0'), isTrue);
    expect(isNewer('v0.10.0', '0.9.9'), isTrue);
    expect(isNewer('v1.0', '0.9.9+7'), isTrue);
    expect(isNewer('v0.1.0', '0.1.0+3'), isFalse);
    expect(isNewer('v0.1.0', '0.2.0'), isFalse);
  });

  group('sunucuyla', () {
    late HttpServer server;
    late Directory dir;
    final payload = utf8.encode('kurulum');
    var digest = '';
    var status = 200;

    setUp(() async {
      status = 200;
      digest = 'sha256:${sha256.convert(payload)}';
      dir = Directory.systemTemp.createTempSync('guncelleme');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final base = 'http://127.0.0.1:${server.port}';
      server.listen((r) {
        if (r.uri.path == '/setup') {
          r.response.add(payload);
        } else {
          r.response.statusCode = status;
          r.response.write(
            jsonEncode({
              'tag_name': 'v0.2.0',
              'html_url': '$base/sayfa',
              'assets': [
                {
                  'name': Updater.installerName,
                  'digest': digest,
                  'browser_download_url': '$base/setup',
                },
              ],
            }),
          );
        }
        r.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
      dir.deleteSync(recursive: true);
    });

    Updater make({String version = '0.1.0', bool self = true}) => Updater(
      feed: Uri.parse('http://127.0.0.1:${server.port}/latest'),
      currentVersion: version,
      selfUpdate: self,
      directory: dir,
    );

    test('yeni sürüm iner ve doğrulanır', () async {
      final u = make();
      await u.check();
      expect(u.status, UpdateStatus.ready);
      expect(u.latest, '0.2.0');
      expect((dir.listSync().single as File).readAsBytesSync(), payload);
    });
    test('özeti tutmayan dosya silinir ve kurulmaz', () async {
      digest = 'sha256:${'0' * 64}';
      final u = make();
      await u.check();
      expect(u.status, UpdateStatus.failed);
      expect(dir.listSync(), isEmpty);
      expect(await u.install(relaunch: false), isFalse);
    });
    test('özeti olmayan dosya reddedilir', () async {
      digest = '';
      final u = make();
      await u.check();
      expect(u.status, UpdateStatus.failed);
      expect(dir.listSync(), isEmpty);
    });
    test('kurulu olmayan kopya yalnızca haber verir', () async {
      final u = make(self: false);
      await u.check();
      expect(u.status, UpdateStatus.available);
      expect(dir.listSync(), isEmpty);
    });
    test('güncel, yayımsız ve hatalı durumlar', () async {
      final same = make(version: '0.2.0');
      await same.check();
      expect(same.status, UpdateStatus.upToDate);
      status = 404;
      final none = make();
      await none.check();
      expect(none.status, UpdateStatus.upToDate);
      status = 500;
      final bad = make();
      await bad.check();
      expect(bad.status, UpdateStatus.failed);
    });
  });
}
