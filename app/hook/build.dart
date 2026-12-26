// Rust motorunu derleyip uygulamaya ekler. Flutter bunu her platformda
// `flutter run/build/test` sırasında kendiliğinden çalıştırır.
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  final code = input.config.code;
  final os = code.targetOS;
  final arch = code.targetArchitecture;
  final triple = _triple(code);
  final engine = Directory.fromUri(input.packageRoot.resolve('../engine/'));

  final env = <String, String>{};
  final flags = <String>[];
  if (os == OS.android) {
    final compiler = code.cCompiler;
    if (compiler == null) throw StateError('Android NDK bulunamadı');
    final bin = File.fromUri(compiler.compiler).parent.path;
    final prefix = arch == Architecture.arm
        ? 'armv7a-linux-androideabi'
        : triple;
    final ext = Platform.isWindows ? '.cmd' : '';
    final clang = '$bin/$prefix${code.android.targetNdkApi}-clang';
    final key = triple.replaceAll('-', '_');
    env['CC_$key'] = '$clang$ext';
    env['CXX_$key'] = '$clang++$ext';
    env['AR_$key'] = File.fromUri(compiler.archiver).path;
    env['CARGO_TARGET_${key.toUpperCase()}_LINKER'] = '$clang$ext';
    // Yeni Android cihazlarının 16 KB bellek sayfaları için.
    flags.add('-Clink-arg=-Wl,-z,max-page-size=16384');
  } else if (os == OS.macOS || os == OS.iOS) {
    final ios = os == OS.iOS;
    env[ios ? 'IPHONEOS_DEPLOYMENT_TARGET' : 'MACOSX_DEPLOYMENT_TARGET'] =
        '${ios ? code.iOS.deploymentVersion.major : code.macOS.deploymentVersion.major}.0';
    if (!ios) {
      // Xcode içinden çağrılınca derleyici SDK'yı kendiliğinden bulamıyor.
      final sdk = await Process.run('xcrun', [
        '--sdk',
        'macosx',
        '--show-sdk-path',
      ]);
      if (sdk.exitCode != 0) throw Exception('macOS SDK yok: ${sdk.stderr}');
      env['SDKROOT'] = (sdk.stdout as String).trim();
    }
    // Flutter paketlerken kütüphanenin kayıtlı yolunu değiştirir; yer bırak.
    flags.add('-Clink-arg=-Wl,-headerpad_max_install_names');
  }
  if (flags.isNotEmpty) {
    env['CARGO_TARGET_${triple.replaceAll('-', '_').toUpperCase()}_RUSTFLAGS'] =
        flags.join(' ');
  }

  final result = await Process.run(
    'cargo',
    ['build', '--release', '--lib', '--locked', '--target', triple],
    workingDirectory: engine.path,
    environment: env,
  );
  if (result.exitCode != 0) {
    throw Exception('Motor derlenemedi ($triple):\n${result.stderr}');
  }

  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: 'engine.dart',
      linkMode: DynamicLoadingBundled(),
      file: engine.uri.resolve(
        'target/$triple/release/${os.dylibFileName('negatif_engine')}',
      ),
    ),
  );
  for (final dir in ['src', 'cpp']) {
    output.dependencies.addAll(
      Directory.fromUri(engine.uri.resolve('$dir/'))
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.absolute.uri),
    );
  }
  for (final f in ['Cargo.toml', 'Cargo.lock', 'build.rs']) {
    output.dependencies.add(engine.uri.resolve(f));
  }
});

String _triple(CodeConfig code) {
  final cpu = switch (code.targetArchitecture) {
    Architecture.arm64 => 'aarch64',
    Architecture.x64 => 'x86_64',
    Architecture.arm => 'armv7',
    final a => throw UnsupportedError('Desteklenmeyen işlemci: $a'),
  };
  return switch (code.targetOS) {
    OS.linux => '$cpu-unknown-linux-gnu',
    OS.windows => '$cpu-pc-windows-msvc',
    OS.macOS => '$cpu-apple-darwin',
    OS.android =>
      cpu == 'armv7' ? 'armv7-linux-androideabi' : '$cpu-linux-android',
    OS.iOS when code.iOS.targetSdk == IOSSdk.iPhoneOS => '$cpu-apple-ios',
    OS.iOS => cpu == 'x86_64' ? 'x86_64-apple-ios' : '$cpu-apple-ios-sim',
    final os => throw UnsupportedError('Desteklenmeyen sistem: $os'),
  };
}
