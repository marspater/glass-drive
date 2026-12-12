import 'dart:math' as math;

/// Parsed representation of a Glass Drive smart search query.
class ParsedSmartSearch {
  const ParsedSmartSearch({
    required this.rawQuery,
    required this.freeTerms,
    required this.exactPhrases,
    required this.negatedTerms,
    required this.resolutions,
    required this.orientations,
    required this.minDurationMs,
    required this.maxDurationMs,
    required this.minSizeBytes,
    required this.maxSizeBytes,
    required this.folderFilters,
    required this.extensions,
    required this.years,
    required this.watchedFilter,
    this.starredFilter,
    this.minRating,
    this.maxRating,
    this.sharedOnly = false,
    this.modifiedWithinDays,
    this.fileKinds = const <String>{},
  });

  final String rawQuery;
  final List<String> freeTerms;
  final List<String> exactPhrases;
  final List<String> negatedTerms;
  final Set<String> resolutions; // '4k', '1080p', '720p', 'hd'
  final Set<String> orientations; // 'portrait', 'landscape'
  final int? minDurationMs;
  final int? maxDurationMs;
  final int? minSizeBytes;
  final int? maxSizeBytes;
  final List<String> folderFilters;
  final List<String> extensions;
  final List<String> years;
  final bool? watchedFilter; // true = watched, false = unwatched
  final bool? starredFilter; // true = favorites/starred
  final int? minRating; // 1..5 stars
  final int? maxRating; // rated files only: unrated never match
  final bool sharedOnly; // shared or Shared-with-me
  final int? modifiedWithinDays; // e.g. 7 or 30
  final Set<String> fileKinds; // 'video', 'image', 'audio', 'pdf', 'doc'

  bool get hasTextTerms => freeTerms.isNotEmpty || exactPhrases.isNotEmpty;

  /// All positive terms/phrases that should be highlighted in the UI.
  List<String> get matchedTerms => <String>[...exactPhrases, ...freeTerms];

  /// Builds an FTS5 `MATCH` expression for [freeTerms], or `null` if none.
  String? buildFtsMatchQuery() {
    if (freeTerms.isEmpty) return null;
    final parts = <String>[];
    for (final term in freeTerms) {
      final cleaned = term.replaceAll('"', '').trim();
      if (cleaned.isEmpty) continue;
      parts.add('"$cleaned"*');
    }
    if (parts.isEmpty) return null;
    return parts.join(' AND ');
  }
}

class SmartSearchParser {
  // unicode61 indexes letters, numbers and private-use characters.
  static final RegExp _indexedCharacter = RegExp(
    r'[\p{L}\p{N}\p{Co}]',
    unicode: true,
  );
  static final RegExp _tokenRegex = RegExp(r'-?"[^"]*"|\S+');
  static final RegExp _durOpRegex = RegExp(
    r'^(?:dur:)?([<>])(\d+(?:\.\d+)?)(s|m|h)$',
    caseSensitive: false,
  );
  static final RegExp _sizeOpRegex = RegExp(
    r'^size:([<>])(\d+(?:\.\d+)?)(b|kb|mb|gb|tb)?$',
    caseSensitive: false,
  );
  static final RegExp _yearRegex = RegExp(
    r'^year:(\d{4})$',
    caseSensitive: false,
  );

  static ParsedSmartSearch parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const ParsedSmartSearch(
        rawQuery: '',
        freeTerms: <String>[],
        exactPhrases: <String>[],
        negatedTerms: <String>[],
        resolutions: <String>{},
        orientations: <String>{},
        minDurationMs: null,
        maxDurationMs: null,
        minSizeBytes: null,
        maxSizeBytes: null,
        folderFilters: <String>[],
        extensions: <String>[],
        years: <String>[],
        watchedFilter: null,
      );
    }

    final freeTerms = <String>[];
    final exactPhrases = <String>[];
    final negatedTerms = <String>[];
    final resolutions = <String>{};
    final orientations = <String>{};
    int? minDurationMs;
    int? maxDurationMs;
    int? minSizeBytes;
    int? maxSizeBytes;
    final folderFilters = <String>[];
    final extensions = <String>[];
    final years = <String>[];
    bool? watchedFilter;
    bool? starredFilter;
    int? minRating;
    int? maxRating;
    var sharedOnly = false;
    int? modifiedWithinDays;
    final fileKinds = <String>{};

    for (final match in _tokenRegex.allMatches(trimmed)) {
      final token = match.group(0)!;
      final lower = token.toLowerCase();

      // Exact phrase: "foo bar"
      if (token.startsWith('"') && token.endsWith('"') && token.length >= 2) {
        final phrase = token.substring(1, token.length - 1).trim();
        if (phrase.isNotEmpty) {
          exactPhrases.add(phrase);
        }
        continue;
      }

      // Negated phrase: -"foo bar"
      if (token.startsWith('-"') && token.endsWith('"') && token.length >= 3) {
        final phrase = token.substring(2, token.length - 1).trim();
        if (phrase.isNotEmpty) {
          negatedTerms.add(phrase);
        }
        continue;
      }

      // Resolution, orientation, watched, and duration keywords
      switch (lower) {
        case '4k' || '1080p' || '720p' || 'hd':
          resolutions.add(lower);
          continue;
        case 'vertical' || 'portrait':
          orientations.add('portrait');
          continue;
        case 'landscape':
          orientations.add('landscape');
          continue;
        case 'watched':
          watchedFilter = true;
          continue;
        case 'unwatched':
          watchedFilter = false;
          continue;
        case 'short':
          maxDurationMs = _minNullable(maxDurationMs, 5 * 60 * 1000);
          continue;
        case 'long':
          minDurationMs = _maxNullable(minDurationMs, 20 * 60 * 1000);
          continue;
        case 'fav' || 'starred' || 'favorite' || 'favorites':
          starredFilter = true;
          continue;
        case '5star' || '5stars':
          minRating = _maxNullable(minRating, 5);
          continue;
        case '4star' || '4stars':
          minRating = _maxNullable(minRating, 4);
          continue;
        case 'rated':
          minRating = _maxNullable(minRating, 1);
          continue;
        case 'shared':
          sharedOnly = true;
          continue;
        case 'recent' || '7d':
          modifiedWithinDays = _minNullable(modifiedWithinDays, 7);
          continue;
        case '30d':
          modifiedWithinDays = _minNullable(modifiedWithinDays, 30);
          continue;
      }

      // Rating filter: rating:5, rating:>=4, rating:>3, rating:<=2, rating:<3
      if (lower.startsWith('rating:')) {
        final m = RegExp(r'^(>=|<=|>|<)?([1-5])$')
            .firstMatch(lower.substring(7));
        if (m != null) {
          final n = int.parse(m.group(2)!);
          switch (m.group(1)) {
            case '<=':
              maxRating = _minNullable(maxRating, n);
            case '<':
              maxRating = _minNullable(maxRating, n - 1);
            case '>':
              minRating = _maxNullable(minRating, n + 1);
            default:
              minRating = _maxNullable(minRating, n);
          }
          continue;
        }
      }

      // Type filter: type:video, type:image, type:doc, type:pdf, type:audio
      if (lower.startsWith('type:') && lower.length > 5) {
        final kind = switch (lower.substring(5)) {
          'video' || 'videos' => 'video',
          'image' || 'images' || 'photo' || 'photos' => 'image',
          'audio' || 'music' => 'audio',
          'pdf' || 'pdfs' => 'pdf',
          'doc' || 'docs' || 'document' || 'documents' => 'doc',
          _ => '',
        };
        if (kind.isNotEmpty) {
          fileKinds.add(kind);
          continue;
        }
      }
      final durMatch = _durOpRegex.firstMatch(lower);
      if (durMatch != null) {
        final op = durMatch.group(1)!;
        final numVal = double.tryParse(durMatch.group(2)!) ?? 0;
        final unit = durMatch.group(3)!;
        final multMs = switch (unit) {
          's' => 1000,
          'm' => 60 * 1000,
          'h' => 3600 * 1000,
          _ => 1000,
        };
        final msVal = numVal * multMs;
        if (!msVal.isFinite) continue; // .round() throws on Infinity
        final ms = msVal.round();
        if (op == '>') {
          minDurationMs = _maxNullable(minDurationMs, ms);
        } else {
          maxDurationMs = _minNullable(maxDurationMs, ms);
        }
        continue;
      }

      // Size operators
      final sizeMatch = _sizeOpRegex.firstMatch(lower);
      if (sizeMatch != null) {
        final op = sizeMatch.group(1)!;
        final numVal = double.tryParse(sizeMatch.group(2)!) ?? 0;
        final unit = (sizeMatch.group(3) ?? 'b').toLowerCase();
        final mult = switch (unit) {
          'kb' => 1024,
          'mb' => 1024 * 1024,
          'gb' => 1024 * 1024 * 1024,
          'tb' => 1024 * 1024 * 1024 * 1024,
          _ => 1,
        };
        final bytesVal = numVal * mult;
        if (!bytesVal.isFinite) continue;
        final bytes = bytesVal.round();
        if (op == '>') {
          minSizeBytes = _maxNullable(minSizeBytes, bytes);
        } else {
          maxSizeBytes = _minNullable(maxSizeBytes, bytes);
        }
        continue;
      }

      // Folder filter: in:<folder>
      if (lower.startsWith('in:') && token.length > 3) {
        folderFilters.add(token.substring(3));
        continue;
      }

      // Extension filter: ext:mp4
      if (lower.startsWith('ext:') && token.length > 4) {
        final ext = lower.substring(4).replaceFirst(RegExp(r'^\.'), '');
        if (ext.isNotEmpty) {
          extensions.add(ext);
        }
        continue;
      }

      // Year filter: year:2026
      final yearMatch = _yearRegex.firstMatch(lower);
      if (yearMatch != null) {
        years.add(yearMatch.group(1)!);
        continue;
      }

      // Negated free term: -foo
      if (token.startsWith('-') && token.length > 1) {
        negatedTerms.add(token.substring(1));
        continue;
      }

      if (_indexedCharacter.hasMatch(token)) {
        freeTerms.add(token);
      } else {
        // Punctuation is searchable literally but cannot form an FTS token.
        exactPhrases.add(token);
      }
    }

    return ParsedSmartSearch(
      rawQuery: trimmed,
      freeTerms: freeTerms,
      exactPhrases: exactPhrases,
      negatedTerms: negatedTerms,
      resolutions: resolutions,
      orientations: orientations,
      minDurationMs: minDurationMs,
      maxDurationMs: maxDurationMs,
      minSizeBytes: minSizeBytes,
      maxSizeBytes: maxSizeBytes,
      folderFilters: folderFilters,
      extensions: extensions,
      years: years,
      watchedFilter: watchedFilter,
      starredFilter: starredFilter,
      minRating: minRating,
      maxRating: maxRating,
      sharedOnly: sharedOnly,
      modifiedWithinDays: modifiedWithinDays,
      fileKinds: fileKinds,
    );
  }

  static int _maxNullable(int? current, int next) =>
      current == null ? next : math.max(current, next);

  static int _minNullable(int? current, int next) =>
      current == null ? next : math.min(current, next);

  /// Scores a candidate video against [parsed] for smart relevance ranking:
  /// exact phrase > filename prefix > FTS5 word match > fuzzy > folder path match.
  static int scoreVideo({
    required String name,
    required String relPath,
    required ParsedSmartSearch parsed,
    bool isFuzzy = false,
  }) {
    if (!parsed.hasTextTerms) return 0;

    final nameLower = name.toLowerCase();
    final pathLower = relPath.toLowerCase();
    var score = isFuzzy ? 10 : 0;

    for (final phrase in parsed.exactPhrases) {
      final pLower = phrase.toLowerCase();
      if (nameLower.contains(pLower)) {
        score += 1000;
        if (nameLower.startsWith(pLower)) {
          score += 250;
        }
      } else if (pathLower.contains(pLower)) {
        score += 300;
      }
    }

    for (final term in parsed.freeTerms) {
      final tLower = term.toLowerCase();
      if (nameLower.startsWith(tLower)) {
        score += 500;
      } else if (nameLower.contains(tLower)) {
        score += 250;
      } else if (pathLower.contains(tLower)) {
        score += 80;
      }
    }

    return score;
  }

  /// Returns true if [term] fuzzy-matches any word in [name] or [relPath]
  /// (bounded Levenshtein distance or tight subsequence).
  static bool fuzzyMatches({
    required String term,
    required String name,
    required String relPath,
  }) {
    final t = term.toLowerCase();
    // Too short for a typo: it must appear as typed, or a query with one
    // short word could never match.
    if (t.length < 3) return '$name $relPath'.toLowerCase().contains(t);

    final maxDist = t.length >= 6 ? 2 : 1;
    final words = '$name $relPath'
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.isNotEmpty);

    for (final w in words) {
      if (w.contains(t)) return true;
      if ((w.length - t.length).abs() <= maxDist &&
          levenshtein(w, t) <= maxDist) {
        return true;
      }
    }

    return _isTightSubsequence(t, name.toLowerCase());
  }

  static bool _isTightSubsequence(String needle, String haystack) {
    if (needle.length < 4 || needle.length > haystack.length) return false;
    var ni = 0;
    var firstMatch = -1;
    var lastMatch = -1;
    for (var hi = 0; hi < haystack.length && ni < needle.length; hi++) {
      if (haystack.codeUnitAt(hi) == needle.codeUnitAt(ni)) {
        if (firstMatch == -1) firstMatch = hi;
        lastMatch = hi;
        ni++;
      }
    }
    if (ni != needle.length) return false;
    return (lastMatch - firstMatch) <= needle.length * 2;
  }

  static int levenshtein(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;

    var prev = List<int>.generate(b.length + 1, (i) => i);
    var curr = List<int>.filled(b.length + 1, 0);

    for (var i = 0; i < a.length; i++) {
      curr[0] = i + 1;
      for (var j = 0; j < b.length; j++) {
        final cost = a.codeUnitAt(i) == b.codeUnitAt(j) ? 0 : 1;
        curr[j + 1] = math.min(
          math.min(curr[j] + 1, prev[j + 1] + 1),
          prev[j] + cost,
        );
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }
    return prev[b.length];
  }
}
