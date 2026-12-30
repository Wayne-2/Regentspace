import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Regentspace Build Server
///
/// Endpoints:
///   GET  /health        — Health check
///   POST /build         — Submit build JSON, start APK build
///   GET  /status/{id}   — Check build status
///   POST /cancel/{id}   — Cancel a running build
///   GET  /download/{id} — Download completed APK
///
/// Retention: completed APKs are kept for 4 hours (storage conservation),
/// then deleted; the build record expires with them. Clients are told
/// the deadline via `expiresAt` in /status responses.

void main(List<String> args) async {
  final port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8080;

  final serverDir = Directory.current;
  final builderDir = Directory(p.join(serverDir.path, '..'));
  final buildScript = File(p.join(builderDir.path, 'build.sh'));

  if (!buildScript.existsSync()) {
    stderr.writeln('[FATAL] build.sh not found at ${buildScript.path}');
    exit(1);
  }

  // Reload builds persisted by a previous process run so completed APKs
  // survive server restarts. (Previously every restart wiped all builds,
  // so /status and /download returned "Build not found" for apps the
  // client still listed as ready.)
  final builds = <String, _Build>{};
  _loadPersistedBuilds(builderDir, builds);

  stdout.writeln('[Server] Builder: ${builderDir.path}');
  stdout.writeln('[Server] Listening on http://0.0.0.0:$port');

  final server = await HttpServer.bind(InternetAddress('0.0.0.0'), port);

  // Periodic retention sweep: delete completed builds older than 4h.
  Timer.periodic(const Duration(minutes: 5), (_) {
    final now = DateTime.now();
    for (final build in builds.values.toList()) {
      if (build.phase == _Phase.completed && build._isExpired(now)) {
        stdout.writeln('[Server] Expiring build ${build.id} (>${_retention.inHours}h old)');
        build._expire();
        builds.remove(build.id);
      }
    }
  });

  await for (final request in server) {
    _setCorsHeaders(request.response);

    if (request.method == 'OPTIONS') {
      request.response.statusCode = 204;
      await request.response.close();
      continue;
    }

    try {
      await _handleRequest(request, builderDir, builds);
    } catch (e, st) {
      stderr.writeln('[ERROR] $e\n$st');
      _json(request.response, 500, {'error': '$e'});
      await request.response.close();
    }
  }
}

// ─── Request Router ───────────────────────────────────────────────

Future<void> _handleRequest(
  HttpRequest request,
  Directory builderDir,
  Map<String, _Build> builds,
) async {
  final path = request.uri.path;

  // GET /health
  if (path == '/health' && request.method == 'GET') {
    _json(request.response, 200, {
      'status': 'ok',
      'buildId': Platform.environment['BUILD_ID'] ?? 'unknown',
      'activeBuilds': builds.values.where((b) => b.phase == _Phase.running).length,
      'timestamp': DateTime.now().toIso8601String(),
    });
    await request.response.close();
    return;
  }

  // POST /build
  if (path == '/build' && request.method == 'POST') {
    await _handleBuild(request, builderDir, builds);
    return;
  }

  // GET /status/{id}
  if (path.startsWith('/status/') && request.method == 'GET') {
    final id = path.substring('/status/'.length);
    final build = builds[id];
    if (build == null) {
      _json(request.response, 404, {'error': 'Build not found'});
    } else {
      _json(request.response, 200, build.toJson());
    }
    await request.response.close();
    return;
  }

  // POST /cancel/{id}
  if (path.startsWith('/cancel/') && request.method == 'POST') {
    final id = path.substring('/cancel/'.length);
    final build = builds[id];
    if (build == null) {
      _json(request.response, 404, {'error': 'Build not found'});
    } else if (build.phase != _Phase.running) {
      _json(request.response, 400, {'error': 'Build is not active', 'status': build.phase.name});
    } else {
      build.cancel();
      _json(request.response, 200, {'status': 'cancelled', 'buildId': id});
    }
    await request.response.close();
    return;
  }

  // GET /download/{id}
  if (path.startsWith('/download/') && request.method == 'GET') {
    final id = path.substring('/download/'.length);
    final build = builds[id];
    if (build == null || build.apkPath == null) {
      _json(request.response, 404, {'error': 'Build not found or APK not ready'});
      await request.response.close();
      return;
    }
    if (build._isExpired(DateTime.now())) {
      _json(request.response, 410, {
        'error': 'APK expired (retained for 4 hours to conserve storage). Please rebuild.',
        'expiresAt': build.expiresAt.toIso8601String(),
      });
      await request.response.close();
      return;
    }
    final apkFile = File(build.apkPath!);
    if (!apkFile.existsSync()) {
      _json(request.response, 404, {'error': 'APK file no longer exists on server'});
      await request.response.close();
      return;
    }
    final filename = '${build.appId}-v${build.version}.apk';
    request.response.headers.set('Content-Type', 'application/vnd.android.package-archive');
    request.response.headers.set('Content-Disposition', 'attachment; filename="$filename"');
    request.response.headers.set('Content-Length', '${apkFile.lengthSync()}');
    await apkFile.openRead().pipe(request.response);
    return;
  }

  _json(request.response, 404, {
    'error': 'Not found',
    'endpoints': {
      'GET /health': 'Health check',
      'POST /build': 'Submit build JSON',
      'GET /status/{id}': 'Check build progress',
      'POST /cancel/{id}': 'Cancel a build',
      'GET /download/{id}': 'Download APK',
    },
  });
  await request.response.close();
}

// ─── Build Handler ────────────────────────────────────────────────

Future<void> _handleBuild(
  HttpRequest request,
  Directory builderDir,
  Map<String, _Build> builds,
) async {
  final body = await utf8.decoder.bind(request).join();

  Map<String, dynamic> json;
  try {
    json = jsonDecode(body) as Map<String, dynamic>;
  } catch (e) {
    _json(request.response, 400, {'error': 'Invalid JSON: $e'});
    await request.response.close();
    return;
  }

  if (!json.containsKey('app')) {
    _json(request.response, 400, {'error': 'Missing "app" field in JSON'});
    await request.response.close();
    return;
  }

  final appId = (json['app']['id'] as String?) ?? 'app';
  final appName = (json['app']['name'] as String?) ?? 'App';
  final version = (json['app']['version'] as String?) ?? '1.0.0';
  final buildId = '${appId}_${DateTime.now().millisecondsSinceEpoch}';

  final build = _Build(
    id: buildId,
    appId: appId,
    appName: appName,
    version: version,
    json: json,
    builderDir: builderDir,
  );
  builds[buildId] = build;

  stdout.writeln('');
  stdout.writeln('[Build] $buildId — $appName v$version');
  build.start();

  _json(request.response, 200, {
    'buildId': buildId,
    'status': 'building',
    'statusUrl': '/status/$buildId',
    'downloadUrl': '/download/$buildId',
  });
  await request.response.close();
}

/// Load build records persisted under `builds/<id>/build.json` by a previous
/// process run. Directories without a valid record are removed.
void _loadPersistedBuilds(Directory builderDir, Map<String, _Build> builds) {
  final buildsDir = Directory(p.join(builderDir.path, 'builds'));
  if (!buildsDir.existsSync()) return;
  for (final entity in buildsDir.listSync()) {
    if (entity is! Directory) continue;
    final recordFile = File(p.join(entity.path, 'build.json'));
    if (!recordFile.existsSync()) {
      entity.deleteSync(recursive: true);
      continue;
    }
    try {
      final record = jsonDecode(recordFile.readAsStringSync()) as Map<String, dynamic>;
      final build = _Build.fromRecord(record, builderDir);
      if (build.phase == _Phase.completed && build._isExpired(DateTime.now())) {
        stdout.writeln('[Server] Purging expired build ${build.id} on startup');
        build._expire();
        continue;
      }
      builds[build.id] = build;
      stdout.writeln('[Server] Restored build ${build.id} (${build.phase.name})');
    } catch (e) {
      stderr.writeln('[Server] Discarding corrupt build record at ${entity.path}: $e');
      entity.deleteSync(recursive: true);
    }
  }
}

// ─── Build Model ──────────────────────────────────────────────────

enum _Phase { queued, running, completed, failed, cancelled }

/// How long a completed APK is retained before storage reclamation.
const Duration _retention = Duration(hours: 4);

class _Build {
  final String id;
  final String appId;
  final String appName;
  final String version;
  final Map<String, dynamic> json;
  final Directory builderDir;
  final DateTime createdAt;

  _Phase phase = _Phase.queued;
  String? error;
  String? apkPath;
  int? apkSize;
  Process? _process;

  _Build({
    required this.id,
    required this.appId,
    required this.appName,
    required this.version,
    required this.json,
    required this.builderDir,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  factory _Build.fromRecord(Map<String, dynamic> record, Directory builderDir) {
    final build = _Build(
      id: record['buildId'] as String,
      appId: record['appId'] as String? ?? 'app',
      appName: record['appName'] as String? ?? 'App',
      version: record['version'] as String? ?? '1.0.0',
      json: const {},
      builderDir: builderDir,
      createdAt: DateTime.tryParse(record['createdAt'] as String? ?? ''),
    );
    build.phase = _Phase.values.byName(record['phase'] as String? ?? 'failed');
    build.error = record['error'] as String?;
    build.apkPath = record['apkPath'] as String?;
    build.apkSize = record['apkSize'] as int?;
    if (build.phase == _Phase.running || build.phase == _Phase.queued) {
      build.phase = _Phase.failed;
      build.error = 'Build interrupted by server restart';
    }
    if (build.phase == _Phase.completed &&
        (build.apkPath == null || !File(build.apkPath!).existsSync())) {
      build.phase = _Phase.failed;
      build.error = 'APK file missing after server restart';
      build.apkPath = null;
      build.apkSize = null;
    }
    return build;
  }

  /// Persist this build's record so it can be restored after a restart.
  Future<void> persist() async {
    try {
      final dir = Directory(p.join(builderDir.path, 'builds', id));
      await dir.create(recursive: true);
      await File(p.join(dir.path, 'build.json')).writeAsString(jsonEncode({
        'buildId': id,
        'appId': appId,
        'appName': appName,
        'version': version,
        'phase': phase.name,
        'error': error,
        'apkPath': apkPath,
        'apkSize': apkSize,
        'createdAt': createdAt.toIso8601String(),
      }));
    } catch (e) {
      stderr.writeln('[$id] persist failed: $e');
    }
  }

  void start() {
    phase = _Phase.running;
    _run();
  }

  void cancel() {
    phase = _Phase.cancelled;
    error = 'Cancelled by user';
    _process?.kill(ProcessSignal.sigterm);
    stdout.writeln('[$id] Cancelled');
    persist();
  }

  Future<void> _run() async {
    final tempDir = Directory('/tmp/rs-build-$id');

    try {
      // Write build JSON to temp file
      tempDir.createSync(recursive: true);
      final jsonFile = File(p.join(tempDir.path, 'build.json'));
      jsonFile.writeAsStringSync(jsonEncode(json));

      // Output dir for APK
      final outputDir = Directory(p.join(builderDir.path, 'builds', id));
      outputDir.createSync(recursive: true);

      stdout.writeln('[$id] Starting build.sh...');

      // Run build script
      _process = await Process.start(
        'bash',
        [p.join(builderDir.path, 'build.sh'), jsonFile.path, outputDir.path],
        workingDirectory: builderDir.path,
        environment: {
          'HOME': '/root',
          'PATH': Platform.environment['PATH'] ?? '/usr/local/bin:/usr/bin:/bin',
          'FLUTTER_ROOT': '/opt/flutter',
          'ANDROID_HOME': '/opt/android-sdk',
        },
      );

      // Stream stdout to server logs (build progress) and keep a tail
      // buffer: build.sh merges flutter/gradle output into stdout, so the
      // real failure (e.g. Dart compile errors) is here, not on stderr.
      final stdoutLines = <String>[];
      final stdoutSub = _process!.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
        (line) {
          stdout.writeln('[$id] $line');
          stdoutLines.add(line);
          if (stdoutLines.length > 400) stdoutLines.removeAt(0);
        },
        onError: (e) => stderr.writeln('[$id] stdout error: $e'),
      );

      // Collect stderr (error output) — capped at 50KB
      final stderrBuf = StringBuffer();
      final stderrSub = _process!.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(
        (line) {
          stdout.writeln('[$id] STDERR: $line');
          if (stderrBuf.length < 51200) {
            stderrBuf.writeln(line);
          }
        },
      );

      final exitCode = await _process!.exitCode;
      await stdoutSub.cancel();
      await stderrSub.cancel();

      if (phase == _Phase.cancelled) return;

      if (exitCode != 0) {
        phase = _Phase.failed;
        final err = stderrBuf.toString().trim();
        // Extract just the useful part (skip pub get noise). Compile and
        // Gradle errors land on stdout (build.sh redirects 2>&1), so search
        // the stdout tail first, then stderr.
        error = _extractError('${stdoutLines.join('\n')}\n$err');
        stdout.writeln('[$id] FAILED (exit $exitCode)');
        stdout.writeln('[$id] Error: ${error!.substring(0, error!.length.clamp(0, 500))}');
        return;
      }

      // Find APK
      final apkFiles = outputDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.apk'))
          .toList();

      if (apkFiles.isEmpty) {
        phase = _Phase.failed;
        error = 'Build succeeded but no APK file found';
        stdout.writeln('[$id] No APK found');
        return;
      }

      final apk = apkFiles.first;
      apkPath = apk.path;
      apkSize = apk.lengthSync();
      phase = _Phase.completed;

      final sizeMB = (apkSize! / 1024 / 1024).toStringAsFixed(1);
      stdout.writeln('[$id] DONE — ${p.basename(apk.path)} ($sizeMB MB)');
    } catch (e) {
      phase = _Phase.failed;
      error = '$e';
      stdout.writeln('[$id] ERROR: $e');
    } finally {
      await persist();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  }

  /// Extract the meaningful error from combined build output, skipping
  /// pub get noise. Dart compile errors (`file:line:col: Error: …`) are the
  /// most useful signal and are checked first.
  String _extractError(String output) {
    final dartErrors = output
        .split('\n')
        .where((line) => line.contains(': Error:'))
        .toList();
    if (dartErrors.isNotEmpty) {
      final joined = dartErrors.take(6).join('\n').trim();
      return joined.length > 4000 ? joined.substring(0, 4000) : joined;
    }
    // Look for Gradle/build failure markers
    final markers = ['FAILURE:', 'BUILD FAILED', 'What went wrong:', 'Execution failed'];
    for (final marker in markers) {
      final idx = output.lastIndexOf(marker);
      if (idx >= 0) {
        final slice = output.substring(idx).trim();
        return slice.length > 4000 ? slice.substring(0, 4000) : slice;
      }
    }
    // Fallback: last 5KB
    if (output.length > 5120) {
      return '...${output.substring(output.length - 5120)}';
    }
    return output.trim();
  }

  bool _isExpired(DateTime now) => now.difference(createdAt) > _retention;

  DateTime get expiresAt => createdAt.add(_retention);

  void _expire() {
    try {
      final apk = apkPath == null ? null : File(apkPath!);
      if (apk != null && apk.existsSync()) apk.deleteSync();
    } catch (_) {}
    try {
      final dir = Directory(p.join(builderDir.path, 'builds', id));
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  }

  Map<String, dynamic> toJson() => {
    'buildId': id,
    'appId': appId,
    'appName': appName,
    'version': version,
    'status': phase.name,
    if (error != null) 'error': error,
    if (apkPath != null) 'downloadUrl': '/download/$id',
    if (apkSize != null) 'apkSize': apkSize,
    'createdAt': createdAt.toIso8601String(),
    if (phase == _Phase.completed) 'expiresAt': expiresAt.toIso8601String(),
  };
}

// ─── Helpers ──────────────────────────────────────────────────────

void _setCorsHeaders(HttpResponse response) {
  response.headers.set('Access-Control-Allow-Origin', '*');
  response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  response.headers.set('Access-Control-Allow-Headers', 'Content-Type');
}

void _json(HttpResponse response, int statusCode, Map<String, dynamic> body) {
  response.statusCode = statusCode;
  final encoded = utf8.encode(jsonEncode(body));
  response.headers.set('Content-Type', 'application/json; charset=utf-8');
  response.headers.set('Content-Length', '${encoded.length}');
  response.add(encoded);
}
