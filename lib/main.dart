import 'dart:convert';
import 'dart:io';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

void main() => runApp(const MusicOrganizerApp());

class AppPalette {
  static const bg = Color(0xFF0C0D11);
  static const surface = Color(0xFF15171E);
  static const surfaceElevated = Color(0xFF1E212B);
  static const border = Color(0xFF282C38);
  static const accent = Color(0xFFFFA040); // Warm hi-fi amber
  static const accentDim = Color(0x33FFA040);
  static const textPrimary = Color(0xFFF2F3F7);
  static const textSecondary = Color(0xFF8C92A4);
  static const danger = Color(0xFFE56B6F);
  static const ok = Color(0xFF52B788);
}

class MusicOrganizerApp extends StatelessWidget {
  const MusicOrganizerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Music organizer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppPalette.bg,
        colorScheme: const ColorScheme.dark(
          primary: AppPalette.accent,
          onPrimary: Color(0xFF1A1208),
          surface: AppPalette.surface,
          onSurface: AppPalette.textPrimary,
          secondary: AppPalette.surfaceElevated,
        ),
        fontFamily: 'Roboto',
      ),
      home: const OrganizerHome(),
    );
  }
}

class OrganizerConfig {
  bool preferAlbumArtist = true;
  bool deleteDuplicates = true;
  bool upgradeQuality = true;
  bool moveCompanions = true;
  bool cleanJunk = true;
  bool removeEmptyDirs = true;
  String ignoredDirs = 'gnome-ext-hanabi,.git,recordings';
  String junkExts = '.part,.ytdl,.tmp';

  Set<String> get ignoredDirSet => ignoredDirs
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toSet();

  Set<String> get junkExtSet => junkExts
      .split(',')
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toSet();
}

class AudioEntry {
  final File file;
  final String targetArtist;
  final String targetAlbum;
  final String title;
  final String ext;
  final int bitrate;
  final int size;
  final String hash;

  AudioEntry({
    required this.file,
    required this.targetArtist,
    required this.targetAlbum,
    required this.title,
    required this.ext,
    required this.bitrate,
    required this.size,
    required this.hash,
  });

  int get formatScore => switch (ext) {
        '.flac' => 100,
        '.alac' => 95,
        '.wav' => 90,
        '.m4a' => 50,
        '.opus' => 45,
        '.ogg' => 40,
        '.mp3' => 30,
        '.aac' => 25,
        '.wma' => 10,
        _ => 0,
      };

  int compareQuality(AudioEntry other) {
    final f = formatScore.compareTo(other.formatScore);
    if (f != 0) return f;
    final b = bitrate.compareTo(other.bitrate);
    if (b != 0) return b;
    return size.compareTo(other.size);
  }
}

class ScanPlan {
  final List<(File, File)> audioMoves = [];
  final List<(File, File)> companionMoves = [];
  final List<File> dupesToDelete = [];
  final List<File> junkToDelete = [];
  final int totalAudio;

  ScanPlan(this.totalAudio);

  bool get isEmpty =>
      audioMoves.isEmpty &&
      companionMoves.isEmpty &&
      dupesToDelete.isEmpty &&
      junkToDelete.isEmpty;
}

class OrganizerHome extends StatefulWidget {
  const OrganizerHome({super.key});

  @override
  State<OrganizerHome> createState() => _OrganizerHomeState();
}

class _OrganizerHomeState extends State<OrganizerHome> {
  static const _audioExts = {
    '.mp3',
    '.flac',
    '.m4a',
    '.ogg',
    '.opus',
    '.wav',
    '.aac',
    '.wma',
    '.alac'
  };
  static const _artAndCompExts = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.lrc',
    '.txt',
    '.nfo',
    '.log',
    '.pdf',
    '.cue',
    '.sfv',
    '.m3u',
    '.m3u8'
  };

  final _config = OrganizerConfig();
  final _ignoredCtrl = TextEditingController();
  final _junkCtrl = TextEditingController();
  final _bcUrlCtrl = TextEditingController();

  String? _selectedDir;
  bool _busy = false;
  String _status = 'Select a folder to inspect your library';
  ScanPlan? _plan;
  String? _lastResult;

  @override
  void initState() {
    super.initState();
    _ignoredCtrl.text = _config.ignoredDirs;
    _junkCtrl.text = _config.junkExts;
  }

  @override
  void dispose() {
    _ignoredCtrl.dispose();
    _junkCtrl.dispose();
    _bcUrlCtrl.dispose();
    super.dispose();
  }

  Future<bool> _ensurePermission() async {
    if (!Platform.isAndroid) return true;
    var status = await Permission.manageExternalStorage.status;
    if (!status.isGranted) {
      status = await Permission.manageExternalStorage.request();
    }
    return status.isGranted;
  }

  String _sanitize(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
    if (cleaned.isEmpty) return 'Unknown';
    return cleaned.length > 120 ? cleaned.substring(0, 120) : cleaned;
  }

  String _unescapeHtml(String input) {
    return input
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
  }

  String _normKey(String text) => text
      .toLowerCase()
      .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), '')
      .replaceAll(RegExp(r'[^a-z0-9]+'), '');

  String _extOf(String path) {
    final i = path.lastIndexOf('.');
    return i == -1 ? '' : path.substring(i).toLowerCase();
  }

  String _baseName(String path) => path.split(Platform.pathSeparator).last;

  String _stemOf(String path) {
    final name = _baseName(path);
    final i = name.lastIndexOf('.');
    return i == -1 ? name : name.substring(0, i);
  }

  Future<String> _sha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  File _uniqueDest(Directory dir, String filename) {
    var candidate = File('${dir.path}${Platform.pathSeparator}$filename');
    if (!candidate.existsSync()) return candidate;
    final dot = filename.lastIndexOf('.');
    final stem = dot == -1 ? filename : filename.substring(0, dot);
    final ext = dot == -1 ? '' : filename.substring(dot);
    var i = 1;
    while (true) {
      candidate = File('${dir.path}${Platform.pathSeparator}$stem ($i)$ext');
      if (!candidate.existsSync()) return candidate;
      i++;
    }
  }

  Future<void> _pickFolder() async {
    final ok = await _ensurePermission();
    if (!ok) {
      setState(() => _status = 'Enable "All files access" in Android Settings');
      return;
    }
    final path = await FilePicker.platform.getDirectoryPath();
    if (path != null) {
      setState(() {
        _selectedDir = path;
        _plan = null;
        _lastResult = null;
        _status = 'Ready to scan';
      });
    }
  }

  void _openBandcampSheet() {
    if (_selectedDir == null) {
      setState(() => _status = 'Select a destination folder first');
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppPalette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return Padding(
          padding: EdgeInsets.fromLTRB(
              20, 14, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppPalette.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Bandcamp Downloader',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2),
              ),
              const SizedBox(height: 4),
              Text(
                'Saves to Artist - Year - Album/01 - Track.mp3',
                style: TextStyle(
                    fontSize: 12, color: AppPalette.textSecondary),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _bcUrlCtrl,
                autofocus: true,
                keyboardType: TextInputType.url,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: 'https://artist.bandcamp.com/album/...',
                  hintStyle:
                      const TextStyle(color: AppPalette.textSecondary),
                  filled: true,
                  fillColor: AppPalette.surfaceElevated,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: AppPalette.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: AppPalette.border),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              _pillButton(
                icon: Icons.download_rounded,
                label: 'Download Album',
                onTap: () {
                  final url = _bcUrlCtrl.text.trim();
                  Navigator.pop(ctx);
                  if (url.isNotEmpty) {
                    _downloadBandcamp(url);
                  }
                },
                primary: true,
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _downloadBandcamp(String rawUrl) async {
    if (_selectedDir == null) return;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme || !uri.host.contains('bandcamp.com')) {
      setState(() => _status = 'Please enter a valid Bandcamp URL');
      return;
    }

    setState(() {
      _busy = true;
      _plan = null;
      _lastResult = null;
      _status = 'Fetching Bandcamp page…';
    });

    try {
      final resp = await http.get(
        uri,
        headers: const {'User-Agent': 'Mozilla/5.0 (Android) MusicOrganizer/1.0'},
      );
      if (resp.statusCode != 200) {
        throw Exception('HTTP ${resp.statusCode} while loading page');
      }
      final html = resp.body;

      // Parse data-tralbum JSON from HTML
      final tralbumMatch =
          RegExp(r'data-tralbum="([^"]+)"').firstMatch(html);
      if (tralbumMatch == null) {
        throw Exception('Could not find album/track data on this page');
      }
      final tralbumJson = _unescapeHtml(tralbumMatch.group(1)!);
      final data = jsonDecode(tralbumJson) as Map<String, dynamic>;

      final current = data['current'] as Map<String, dynamic>? ?? {};
      final artist = _sanitize((data['artist'] ?? 'Unknown Artist').toString());
      final album = _sanitize((current['title'] ?? 'Unknown Album').toString());

      String year = '';
      final releaseDate = (current['release_date'] ?? data['album_release_date'] ?? '').toString();
      final yearMatch = RegExp(r'(\d{4})').firstMatch(releaseDate);
      if (yearMatch != null) year = yearMatch.group(1)!;

      final folderName = year.isNotEmpty
          ? _sanitize('$artist - $year - $album')
          : _sanitize('$artist - $album');

      final destDir = Directory(
          '${_selectedDir!}${Platform.pathSeparator}$folderName');
      await destDir.create(recursive: true);

      // Download cover art if available
      final ogImgMatch = RegExp(
        r'<meta\s+property="og:image"\s+content="([^"]+)"',
        caseSensitive: false,
      ).firstMatch(html);
      if (ogImgMatch != null) {
        setState(() => _status = 'Downloading cover art…');
        final imgUrl = ogImgMatch.group(1)!;
        final imgResp = await http.get(Uri.parse(imgUrl));
        if (imgResp.statusCode == 200) {
          final coverFile =
              File('${destDir.path}${Platform.pathSeparator}cover.jpg');
          await coverFile.writeAsBytes(imgResp.bodyBytes);
        }
      }

      // Download tracks
      final trackInfo = (data['trackinfo'] as List<dynamic>? ?? []);
      int saved = 0;
      int skipped = 0;

      for (int i = 0; i < trackInfo.length; i++) {
        final t = trackInfo[i] as Map<String, dynamic>;
        final fileMap = t['file'] as Map<String, dynamic>?;
        final streamUrl = fileMap?['mp3-128']?.toString();
        if (streamUrl == null || streamUrl.isEmpty) {
          skipped++;
          continue;
        }

        final numRaw = t['track_num'] ?? (i + 1);
        final numStr = numRaw.toString().padLeft(2, '0');
        final title = _sanitize((t['title'] ?? 'Track $numStr').toString());
        final outFile = File(
            '${destDir.path}${Platform.pathSeparator}$numStr - $title.mp3');

        setState(() => _status =
            'Downloading ($numStr / ${trackInfo.length}): $title…');

        final fullUrl =
            streamUrl.startsWith('//') ? 'https:$streamUrl' : streamUrl;
        final audioResp = await http.get(Uri.parse(fullUrl));
        if (audioResp.statusCode == 200) {
          await outFile.writeAsBytes(audioResp.bodyBytes);
          saved++;
        } else {
          skipped++;
        }
      }

      _bcUrlCtrl.clear();
      setState(() {
        _status = 'Download complete';
        _lastResult =
            'Saved $saved track(s)${skipped > 0 ? ' ($skipped skipped)' : ''} to "$folderName". Rescan in Poweramp to refresh.';
      });
    } catch (e) {
      setState(() => _status = 'Bandcamp error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _scan() async {
    if (_selectedDir == null) return;
    _config.ignoredDirs = _ignoredCtrl.text;
    _config.junkExts = _junkCtrl.text;

    setState(() {
      _busy = true;
      _plan = null;
      _lastResult = null;
      _status = 'Scanning folder…';
    });

    try {
      final root = Directory(_selectedDir!);
      final ignored = _config.ignoredDirSet;
      final junkExts = _config.junkExtSet;

      final audioFiles = <File>[];
      final junkFiles = <File>[];
      final dirCompanions = <String, List<File>>{};

      await for (final entity
          in root.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = entity.path.substring(root.path.length);
        final parts = rel
            .split(Platform.pathSeparator)
            .where((p) => p.isNotEmpty)
            .toList();
        if (parts.any((p) => ignored.contains(p))) continue;

        final ext = _extOf(entity.path);
        if (_audioExts.contains(ext)) {
          audioFiles.add(entity);
        } else if (junkExts.contains(ext)) {
          junkFiles.add(entity);
        } else if (_artAndCompExts.contains(ext)) {
          dirCompanions.putIfAbsent(entity.parent.path, () => []).add(entity);
        }
      }

      audioFiles.sort((a, b) => a.path.compareTo(b.path));
      final plan = ScanPlan(audioFiles.length);
      if (_config.cleanJunk) plan.junkToDelete.addAll(junkFiles);

      // Group by file size FIRST so we only hash potential exact duplicates
      final sizeCounts = <int, int>{};
      final fileSizes = <String, int>{};
      for (final file in audioFiles) {
        final sz = await file.length();
        fileSizes[file.path] = sz;
        sizeCounts[sz] = (sizeCounts[sz] ?? 0) + 1;
      }

      final hashSeen = <String, AudioEntry>{};
      final songSeen = <String, AudioEntry>{};
      final toMove = <String, (File, Directory)>{};
      final dirTargetMap = <String, Directory>{};

      int processed = 0;
      for (final file in audioFiles) {
        processed++;
        if (processed % 25 == 0) {
          setState(() =>
              _status = 'Reading tags ($processed / ${audioFiles.length})…');
          await Future.delayed(Duration.zero);
        }

        String? artist, album, title;
        int bitrate = 0;

        try {
          final meta = readMetadata(file, getImage: false);
          artist = meta.artist?.trim().isNotEmpty == true ? meta.artist : null;
          album = meta.album;
          title = meta.title;
          bitrate = meta.bitrate ?? 0;
        } catch (_) {}

        final stem = _stemOf(file.path);
        if (artist == null ||
            artist.trim().isEmpty ||
            title == null ||
            title.trim().isEmpty) {
          final segs = stem.split(' - ').map((s) => s.trim()).toList();
          if (segs.length >= 3 && RegExp(r'^\d{1,3}$').hasMatch(segs[0])) {
            artist ??= segs[1];
            title ??= segs.sublist(2).join(' - ');
          } else if (segs.length == 2) {
            if (!RegExp(r'^\d{1,3}$').hasMatch(segs[0])) artist ??= segs[0];
            title ??= segs[1];
          }
        }

        artist = (artist == null || artist.trim().isEmpty)
            ? 'Unknown Artist'
            : artist.trim();
        artist = artist
            .split(RegExp(r'\s+(?:feat\.?|ft\.?|featuring)\s+',
                caseSensitive: false))
            .first;
        album = (album == null || album.trim().isEmpty)
            ? _baseName(file.parent.path)
            : album.trim();
        title = (title == null || title.trim().isEmpty) ? stem : title.trim();

        final targetArtist = _sanitize(artist);
        final targetAlbum = _sanitize(album);
        final destDir = Directory(
            '${root.path}${Platform.pathSeparator}$targetArtist${Platform.pathSeparator}$targetAlbum');

        final size = fileSizes[file.path]!;
        final needsHash =
            _config.deleteDuplicates && (sizeCounts[size] ?? 0) > 1;
        final hash =
            needsHash ? await _sha256(file) : 'size:$size:${file.path}';

        final entry = AudioEntry(
          file: file,
          targetArtist: targetArtist,
          targetAlbum: targetAlbum,
          title: title,
          ext: _extOf(file.path),
          bitrate: bitrate,
          size: size,
          hash: hash,
        );

        if (_config.deleteDuplicates) {
          if (needsHash && hashSeen.containsKey(hash)) {
            plan.dupesToDelete.add(file);
            continue;
          }
          final sKey =
              '${_normKey(targetArtist)}|${_normKey(targetAlbum)}|${_normKey(title)}';
          if (songSeen.containsKey(sKey)) {
            final existing = songSeen[sKey]!;
            if (_config.upgradeQuality && entry.compareQuality(existing) > 0) {
              plan.dupesToDelete.add(existing.file);
              toMove.remove(existing.file.path);
              songSeen[sKey] = entry;
              if (needsHash) hashSeen[hash] = entry;
              toMove[file.path] = (file, destDir);
              dirTargetMap[file.parent.path] = destDir;
            } else {
              plan.dupesToDelete.add(file);
            }
            continue;
          }
          songSeen[sKey] = entry;
          if (needsHash) hashSeen[hash] = entry;
        }

        toMove[file.path] = (file, destDir);
        dirTargetMap[file.parent.path] = destDir;
      }

      for (final (src, destDir) in toMove.values) {
        final dest = File(
            '${destDir.path}${Platform.pathSeparator}${_baseName(src.path)}');
        if (src.path != dest.path) {
          plan.audioMoves.add((src, dest));
        }
      }

      if (_config.moveCompanions) {
        for (final entry in dirCompanions.entries) {
          final targetDir = dirTargetMap[entry.key];
          if (targetDir == null) continue;
          for (final cFile in entry.value) {
            final dest = File(
                '${targetDir.path}${Platform.pathSeparator}${_baseName(cFile.path)}');
            if (cFile.path == dest.path) continue;
            if (dest.existsSync() &&
                await cFile.length() == await dest.length() &&
                await _sha256(cFile) == await _sha256(dest)) {
              plan.dupesToDelete.add(cFile);
            } else {
              plan.companionMoves.add((cFile, dest));
            }
          }
        }
      }

      setState(() {
        _plan = plan;
        _status = plan.isEmpty
            ? 'Library is already clean'
            : '${plan.totalAudio} tracks indexed · Preview ready';
      });
    } catch (e) {
      setState(() => _status = 'Scan error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final plan = _plan;
    if (plan == null || _selectedDir == null) return;

    setState(() {
      _busy = true;
      _status = 'Organizing library…';
    });

    int moved = 0, deleted = 0, removedDirs = 0;

    try {
      for (final (src, dest) in [...plan.audioMoves, ...plan.companionMoves]) {
        if (!src.existsSync()) continue;
        await dest.parent.create(recursive: true);
        final finalDest = dest.existsSync()
            ? _uniqueDest(dest.parent, _baseName(dest.path))
            : dest;
        await src.rename(finalDest.path);
        moved++;
      }

      for (final f in [...plan.dupesToDelete, ...plan.junkToDelete]) {
        if (f.existsSync()) {
          await f.delete();
          deleted++;
        }
      }

      if (_config.removeEmptyDirs) {
        final root = Directory(_selectedDir!);
        final ignored = _config.ignoredDirSet;
        final dirs = <Directory>[];
        await for (final e in root.list(recursive: true, followLinks: false)) {
          if (e is Directory) dirs.add(e);
        }
        dirs.sort((a, b) => b.path.length.compareTo(a.path.length));
        for (final d in dirs) {
          if (ignored.contains(_baseName(d.path))) continue;
          try {
            if (d.existsSync() && d.listSync().isEmpty) {
              await d.delete();
              removedDirs++;
            }
          } catch (_) {}
        }
      }

      setState(() {
        _plan = null;
        _status = 'Organization complete';
        _lastResult =
            'Moved $moved · Removed $deleted · Pruned $removedDirs empty folders. Rescan in Poweramp to refresh.';
      });
    } catch (e) {
      setState(() => _status = 'Apply error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  void _openSettings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppPalette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            void toggle(VoidCallback fn) {
              setSheetState(fn);
              setState(() {});
            }

            return Padding(
              padding: EdgeInsets.fromLTRB(
                  20, 14, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: AppPalette.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Engine Settings',
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.2),
                    ),
                    const SizedBox(height: 8),
                    _settingSwitch(
                      'Deduplicate tracks',
                      'Match exact hash & normalized title',
                      _config.deleteDuplicates,
                      (v) => toggle(() => _config.deleteDuplicates = v),
                    ),
                    _settingSwitch(
                      'Prefer higher quality',
                      'Keep FLAC / higher bitrate copies',
                      _config.upgradeQuality,
                      _config.deleteDuplicates
                          ? (v) => toggle(() => _config.upgradeQuality = v)
                          : null,
                    ),
                    _settingSwitch(
                      'Move companion files',
                      'Keep cover art, .lrc lyrics, .nfo',
                      _config.moveCompanions,
                      (v) => toggle(() => _config.moveCompanions = v),
                    ),
                    _settingSwitch(
                      'Clean incomplete junk',
                      'Remove .part, .ytdl, .tmp files',
                      _config.cleanJunk,
                      (v) => toggle(() => _config.cleanJunk = v),
                    ),
                    _settingSwitch(
                      'Prune empty folders',
                      'Delete leftover dirs after moving',
                      _config.removeEmptyDirs,
                      (v) => toggle(() => _config.removeEmptyDirs = v),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _ignoredCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Ignored folders',
                        labelStyle:
                            const TextStyle(color: AppPalette.textSecondary),
                        filled: true,
                        fillColor: AppPalette.surfaceElevated,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide:
                              const BorderSide(color: AppPalette.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide:
                              const BorderSide(color: AppPalette.border),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _junkCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Junk extensions',
                        labelStyle:
                            const TextStyle(color: AppPalette.textSecondary),
                        filled: true,
                        fillColor: AppPalette.surfaceElevated,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide:
                              const BorderSide(color: AppPalette.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide:
                              const BorderSide(color: AppPalette.border),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _settingSwitch(String title, String subtitle, bool value,
      ValueChanged<bool>? onChanged) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
      subtitle: Text(subtitle,
          style:
              const TextStyle(fontSize: 12, color: AppPalette.textSecondary)),
      activeThumbColor: AppPalette.accent,
      value: value,
      onChanged: onChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final folderLabel = _selectedDir == null
        ? 'No folder selected'
        : _selectedDir!.split(Platform.pathSeparator).last;

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.75),
            radius: 1.05,
            colors: [
              Color(0xFF231B12),
              AppPalette.bg,
            ],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: AppPalette.surfaceElevated,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppPalette.border),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.graphic_eq_rounded,
                              size: 15, color: AppPalette.accent),
                          SizedBox(width: 6),
                          Text(
                            'LIBRARY ENGINE',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.4,
                              color: AppPalette.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: _busy ? null : _openBandcampSheet,
                      icon: const Icon(Icons.download_rounded,
                          color: AppPalette.textPrimary),
                      tooltip: 'Bandcamp Downloader',
                      style: IconButton.styleFrom(
                        backgroundColor: AppPalette.surface,
                        side: const BorderSide(color: AppPalette.border),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      onPressed: _openSettings,
                      icon: const Icon(Icons.tune_rounded,
                          color: AppPalette.textPrimary),
                      tooltip: 'Settings',
                      style: IconButton.styleFrom(
                        backgroundColor: AppPalette.surface,
                        side: const BorderSide(color: AppPalette.border),
                      ),
                    ),
                  ],
                ),

                const Spacer(flex: 1),

                Center(
                  child: Container(
                    width: 148,
                    height: 148,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppPalette.surface,
                      border: Border.all(
                        color: _busy ? AppPalette.accent : AppPalette.border,
                        width: _busy ? 2 : 1,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x55000000),
                          blurRadius: 32,
                          offset: Offset(0, 14),
                        ),
                      ],
                    ),
                    child: Center(
                      child: _busy
                          ? const SizedBox(
                              width: 52,
                              height: 52,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: AppPalette.accent,
                              ),
                            )
                          : const Icon(
                              Icons.album_rounded,
                              size: 62,
                              color: AppPalette.accent,
                            ),
                    ),
                  ),
                ),

                const SizedBox(height: 24),

                Text(
                  folderLabel,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _status,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppPalette.textSecondary,
                  ),
                ),

                const Spacer(flex: 1),

                if (plan != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        vertical: 16, horizontal: 12),
                    decoration: BoxDecoration(
                      color: AppPalette.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: AppPalette.border),
                    ),
                    child: Row(
                      children: [
                        _statCell(
                            'MOVE', plan.audioMoves.length, AppPalette.accent),
                        _divider(),
                        _statCell('ART/LRC', plan.companionMoves.length,
                            AppPalette.textPrimary),
                        _divider(),
                        _statCell('DUPES', plan.dupesToDelete.length,
                            AppPalette.danger),
                        _divider(),
                        _statCell('JUNK', plan.junkToDelete.length,
                            AppPalette.danger),
                      ],
                    ),
                  )
                else if (_lastResult != null)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppPalette.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: AppPalette.ok.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.check_circle_outline_rounded,
                            color: AppPalette.ok, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _lastResult!,
                            style: const TextStyle(
                                fontSize: 12.5,
                                color: AppPalette.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),

                const SizedBox(height: 18),

                Row(
                  children: [
                    Expanded(
                      child: _pillButton(
                        icon: Icons.folder_open_rounded,
                        label: 'Folder',
                        onTap: _busy ? null : _pickFolder,
                        primary: false,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _pillButton(
                        icon: Icons.radar_rounded,
                        label: 'Scan',
                        onTap: (_busy || _selectedDir == null) ? null : _scan,
                        primary: plan == null || plan.isEmpty,
                      ),
                    ),
                  ],
                ),
                if (plan != null && !plan.isEmpty) ...[
                  const SizedBox(height: 10),
                  _pillButton(
                    icon: Icons.auto_fix_high_rounded,
                    label: 'Apply Changes',
                    onTap: _busy ? null : _apply,
                    primary: true,
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _statCell(String label, int value, Color valueColor) {
    return Expanded(
      child: Column(
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: value == 0 ? AppPalette.textSecondary : valueColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: const TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.1,
              color: AppPalette.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider() =>
      Container(width: 1, height: 28, color: AppPalette.border);

  Widget _pillButton({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    required bool primary,
  }) {
    final enabled = onTap != null;
    return Material(
      color: primary
          ? (enabled ? AppPalette.accent : AppPalette.accentDim)
          : AppPalette.surfaceElevated,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: primary ? null : Border.all(color: AppPalette.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 19,
                color: primary
                    ? const Color(0xFF1A1208)
                    : (enabled
                        ? AppPalette.textPrimary
                        : AppPalette.textSecondary),
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: primary
                      ? const Color(0xFF1A1208)
                      : (enabled
                          ? AppPalette.textPrimary
                          : AppPalette.textSecondary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
