import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'thumbnail_image.dart';

/// One candidate frame shown in the 5-frame strip of [CustomThumbnailSheet].
class ThumbnailCandidateFrame {
  const ThumbnailCandidateFrame({
    required this.position,
    required this.timestampMs,
    this.imagePath,
    this.score,
    this.isBest = false,
  });

  /// Relative position in `0.0..1.0` (typically 0.10, 0.25, 0.50, 0.75, 0.90).
  final double position;

  /// Timestamp in milliseconds.
  final int timestampMs;

  /// Local path of the extracted JPEG frame, if available.
  final String? imagePath;

  /// Quality score `0.0..1.0`, if scored.
  final double? score;

  /// Whether this frame was flagged as the best-scoring candidate.
  final bool isBest;
}

/// Modal Liquid Glass sheet for choosing a custom thumbnail for a file/video.
///
/// Displays the current thumbnail quality score, a 5-frame candidate strip, a
/// timestamp scrubber for extracting an arbitrary video frame, and a custom
/// image picker button.
class CustomThumbnailSheet extends StatefulWidget {
  const CustomThumbnailSheet({
    super.key,
    required this.hostBridge,
    required this.file,
    required this.thumbsDirPath,
    required this.onApplyThumbnail,
    required this.onClose,
    this.currentScore,
    this.currentReason,
    this.isBadQuality = false,
    this.initialCandidates = const <ThumbnailCandidateFrame>[],
    this.onSampleCandidates,
    this.onExtractFrameAt,
    this.onPickCustomImage,
    this.onScoreCurrent,
    this.onDiscardCandidates,
  });

  final HostPlatformBridge hostBridge;
  final DriveFile file;
  final String thumbsDirPath;
  final double? currentScore;
  final String? currentReason;
  final bool isBadQuality;
  final List<ThumbnailCandidateFrame> initialCandidates;

  /// Samples candidate frames (typically at `[0.1, 0.25, 0.5, 0.75, 0.9]`).
  final Future<List<ThumbnailCandidateFrame>> Function()? onSampleCandidates;

  /// Extracts a single video frame at [timestampMs] and returns its local path.
  final Future<String?> Function(int timestampMs)? onExtractFrameAt;

  /// Opens a native image picker and returns the chosen local file path.
  final Future<String?> Function()? onPickCustomImage;

  /// Optional trigger to compute the quality score on demand.
  final Future<({double score, bool isBad, String reason})?> Function()?
  onScoreCurrent;

  /// Applies the selected local image path as the file's custom thumbnail.
  final Future<bool> Function(String imagePath) onApplyThumbnail;
  final VoidCallback onClose;

  /// Deletes sampled candidate frames; called on close without a saved Apply.
  final VoidCallback? onDiscardCandidates;

  static const List<double> defaultPositions = <double>[
    0.10,
    0.25,
    0.50,
    0.75,
    0.90,
  ];

  @override
  State<CustomThumbnailSheet> createState() => _CustomThumbnailSheetState();
}

class _CustomThumbnailSheetState extends State<CustomThumbnailSheet> {
  late List<ThumbnailCandidateFrame> _candidates;
  double? _score;
  String? _reason;
  bool _isBad = false;

  int? _selectedCandidateIndex;
  String? _selectedImagePath;
  String? _selectedLabel;
  double _scrubMs = 0;

  bool _sampling = false;
  bool _extracting = false;
  bool _scoring = false;
  bool _applying = false;
  bool _applied = false;
  String? _statusMessage;

  /// Bumped on every selection, so a slow sample or extract that finishes
  /// after the user picked something else does not replace it.
  int _selectionSeq = 0;

  @override
  void initState() {
    super.initState();
    _score = widget.currentScore;
    _reason = widget.currentReason;
    _isBad = widget.isBadQuality;
    _candidates = widget.initialCandidates.isNotEmpty
        ? List<ThumbnailCandidateFrame>.of(widget.initialCandidates)
        : _placeholderCandidates();
    if (widget.file.durationMs > 0) {
      _scrubMs = (widget.file.durationMs * 0.25).roundToDouble();
    }
    final bestIdx = _candidates.indexWhere(
      (c) => c.isBest && c.imagePath != null,
    );
    if (bestIdx >= 0) {
      _selectedCandidateIndex = bestIdx;
      _selectedImagePath = _candidates[bestIdx].imagePath;
      _selectedLabel =
          'Best frame (${_formatMs(_candidates[bestIdx].timestampMs)})';
    }
    // Empty tiles give nothing to choose from: load the frames on open.
    if (widget.initialCandidates.isEmpty && widget.onSampleCandidates != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_sampleCandidates());
      });
    }
  }

  @override
  void dispose() {
    if (!_applied) widget.onDiscardCandidates?.call();
    super.dispose();
  }

  List<ThumbnailCandidateFrame> _placeholderCandidates() {
    final dur = widget.file.durationMs;
    return <ThumbnailCandidateFrame>[
      for (final pos in CustomThumbnailSheet.defaultPositions)
        ThumbnailCandidateFrame(
          position: pos,
          timestampMs: dur > 0 ? (dur * pos).round() : 0,
        ),
    ];
  }

  Future<void> _sampleCandidates() async {
    final cb = widget.onSampleCandidates;
    if (cb == null || _sampling) return;
    final seq = ++_selectionSeq;
    setState(() {
      _sampling = true;
      _statusMessage = 'Sampling 5 candidate frames…';
    });
    try {
      final sampled = await cb();
      if (!mounted) return;
      if (sampled.isEmpty) {
        setState(() {
          _statusMessage = 'Frame sampling unavailable for this container — using Drive thumbnail.';
        });
      } else {
        final bestIdx = sampled.indexWhere(
          (c) => c.isBest && c.imagePath != null,
        );
        final pickIdx = bestIdx >= 0
            ? bestIdx
            : sampled.indexWhere((c) => c.imagePath != null);
        setState(() {
          _candidates = sampled;
          if (pickIdx >= 0 && seq == _selectionSeq) {
            _selectedCandidateIndex = pickIdx;
            _selectedImagePath = sampled[pickIdx].imagePath;
            _selectedLabel =
                'Frame at ${_formatMs(sampled[pickIdx].timestampMs)}';
          }
          _statusMessage = 'Sampled ${sampled.length} candidate frames.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Could not sample frames: $e');
    } finally {
      if (mounted) setState(() => _sampling = false);
    }
  }

  Future<void> _extractAtScrub() async {
    final cb = widget.onExtractFrameAt;
    if (cb == null || _extracting) return;
    final ms = _scrubMs.round();
    final seq = ++_selectionSeq;
    setState(() {
      _extracting = true;
      _statusMessage = 'Extracting frame at ${_formatMs(ms)}…';
    });
    try {
      final path = await cb(ms);
      if (!mounted) return;
      if (path != null && path.isNotEmpty) {
        if (seq != _selectionSeq) return; // the user chose something since
        setState(() {
          _selectedCandidateIndex = null;
          _selectedImagePath = path;
          _selectedLabel = 'Extracted at ${_formatMs(ms)}';
          _statusMessage = 'Frame extracted at ${_formatMs(ms)}.';
        });
      } else {
        setState(() {
          _statusMessage = 'Could not extract frame at ${_formatMs(ms)}.';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Frame extraction failed: $e');
    } finally {
      if (mounted) setState(() => _extracting = false);
    }
  }

  Future<void> _pickCustomImage() async {
    final cb = widget.onPickCustomImage;
    if (cb == null) return;
    try {
      final path = await cb();
      if (!mounted || path == null || path.isEmpty) return;
      final fileName = path.split('/').last;
      _selectionSeq++;
      setState(() {
        _selectedCandidateIndex = null;
        _selectedImagePath = path;
        _selectedLabel = 'Custom image: $fileName';
        _statusMessage = 'Selected custom image "$fileName".';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Could not pick image: $e');
    }
  }

  Future<void> _scoreCurrent() async {
    final cb = widget.onScoreCurrent;
    if (cb == null || _scoring) return;
    setState(() => _scoring = true);
    try {
      final res = await cb();
      if (!mounted) return;
      if (res != null) {
        setState(() {
          _score = res.score;
          _isBad = res.isBad;
          _reason = res.reason;
        });
      }
    } finally {
      if (mounted) setState(() => _scoring = false);
    }
  }

  void _applyIfReady() {
    if (_selectedImagePath != null && !_applying) unawaited(_apply());
  }

  Future<void> _apply() async {
    final path = _selectedImagePath;
    if (path == null || path.isEmpty || _applying) return;
    setState(() => _applying = true);
    try {
      final ok = await widget.onApplyThumbnail(path);
      if (!mounted) return;
      if (ok) {
        _applied = true;
        widget.onClose();
      } else {
        setState(() => _statusMessage = 'Could not save custom thumbnail.');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = 'Error saving thumbnail: $e');
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  void _selectCandidate(int index) {
    final candidate = _candidates[index];
    if (candidate.imagePath == null) {
      if (widget.onExtractFrameAt != null && candidate.timestampMs > 0) {
        setState(() => _scrubMs = candidate.timestampMs.toDouble());
        unawaited(_extractAtScrub());
      } else if (widget.onSampleCandidates != null) {
        unawaited(_sampleCandidates());
      }
      return;
    }
    _selectionSeq++;
    setState(() {
      _selectedCandidateIndex = index;
      _selectedImagePath = candidate.imagePath;
      _selectedLabel = 'Frame at ${_formatMs(candidate.timestampMs)}';
    });
  }

  static String _formatMs(int ms) {
    if (ms <= 0) return '0:00';
    final totalSeconds = ms ~/ 1000;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  Color _scoreColor(DriveGlassPalette palette, double score) {
    if (score < 0.45 || _isBad) return palette.statusRed;
    if (score < 0.65) return palette.statusAmber;
    return palette.statusGreen;
  }

  String _scoreGrade(double score) {
    if (score < 0.45 || _isBad) return 'Low quality';
    if (score < 0.65) return 'Fair';
    return 'Good';
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final file = widget.file;
    final score = _score;
    final hasDuration = file.isVideo && file.durationMs > 0;
    final maxDuration = hasDuration ? file.durationMs.toDouble() : 1000.0;
    final clampedScrub = _scrubMs.clamp(0.0, maxDuration);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
        const SingleActivator(LogicalKeyboardKey.enter): _applyIfReady,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _applyIfReady,
      },
      child: Focus(
        autofocus: true,
        child: Semantics(
          scopesRoute: true,
          explicitChildNodes: true,
          label: 'Choose thumbnail for ${file.name}',
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580, maxHeight: 580),
            child: GlassSurface(
              key: const Key('custom_thumbnail_sheet'),
              hostBridge: widget.hostBridge,
              variant: GlassVariant.popover,
              elevated: true,
              child: Padding(
                padding: const EdgeInsets.all(GlassSpace.lgPlus),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'Choose Thumbnail',
                                style: TextStyle(
                                  fontFamily: DriveGlassTheme.displayFont,
                                  fontSize: GlassType.title,
                                  fontWeight: FontWeight.w600,
                                  color: palette.textPrimary,
                                ),
                              ),
                              const SizedBox(height: GlassSpace.xxs),
                              Text(
                                file.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: GlassType.callout,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        GlassPill(
                          key: const Key('custom_thumb_close'),
                          icon: Icons.close_rounded,
                          chip: true,
                          borderless: true,
                          tooltip: 'Close (Esc)',
                          onTap: widget.onClose,
                        ),
                      ],
                    ),
                    const SizedBox(height: GlassSpace.md),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            // Preview + quality summary (stacks vertically on narrow widths)
                            LayoutBuilder(
                              builder: (context, constraints) {
                                final preview = ClipRRect(
                                  borderRadius: BorderRadius.circular(
                                    GlassRadii.menu,
                                  ),
                                  child: AspectRatio(
                                    aspectRatio: 16 / 9,
                                    child: _buildPreviewImage(palette),
                                  ),
                                );
                                final qualityCard = _buildQualityCard(
                                  palette,
                                  score,
                                );
                                if (constraints.maxWidth < 440) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: <Widget>[
                                      preview,
                                      const SizedBox(height: GlassSpace.md),
                                      qualityCard,
                                    ],
                                  );
                                }
                                return Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    SizedBox(width: 216, child: preview),
                                    const SizedBox(width: GlassSpace.mdPlus),
                                    Expanded(child: qualityCard),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: GlassSpace.lg),
                            // 5-frame candidate strip
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    'CANDIDATE FRAMES',
                                    style: TextStyle(
                                      fontSize: GlassType.caption,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.7,
                                      color: palette.textTertiary,
                                    ),
                                  ),
                                ),
                                if (widget.onSampleCandidates != null)
                                  GlassPill(
                                    key: const Key('thumb_sample_frames'),
                                    chip: true,
                                    icon: Icons.auto_awesome_rounded,
                                    label: _sampling
                                        ? 'Sampling…'
                                        : 'Sample 5 Frames',
                                    onTap: _sampling ? null : _sampleCandidates,
                                  ),
                              ],
                            ),
                            const SizedBox(height: GlassSpace.sm),
                            Row(
                              children: <Widget>[
                                for (
                                  var i = 0;
                                  i < _candidates.length;
                                  i++
                                ) ...[
                                  if (i > 0)
                                    const SizedBox(width: GlassSpace.sm),
                                  Expanded(
                                    child: _CandidateTile(
                                      key: Key('thumb_candidate_$i'),
                                      candidate: _candidates[i],
                                      selected: _selectedCandidateIndex == i,
                                      palette: palette,
                                      timeLabel: _formatMs(
                                        _candidates[i].timestampMs,
                                      ),
                                      onTap: () => _selectCandidate(i),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (hasDuration) ...<Widget>[
                              const SizedBox(height: GlassSpace.lg),
                              Text(
                                'TIMESTAMP SCRUBBER',
                                style: TextStyle(
                                  fontSize: GlassType.caption,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.7,
                                  color: palette.textTertiary,
                                ),
                              ),
                              const SizedBox(height: GlassSpace.xs),
                              LayoutBuilder(
                                builder: (context, constraints) {
                                  final sliderRow = Row(
                                    children: <Widget>[
                                      Text(
                                        _formatMs(clampedScrub.round()),
                                        key: const Key('thumb_scrub_time'),
                                        style: DriveGlassTheme.tabularStyle
                                            .copyWith(
                                              fontSize: GlassType.callout,
                                              fontWeight: FontWeight.w600,
                                              color: palette.textPrimary,
                                            ),
                                      ),
                                      Expanded(
                                        child: Semantics(
                                          label: 'Video timestamp scrubber',
                                          value: _formatMs(
                                            clampedScrub.round(),
                                          ),
                                          child: Slider(
                                            key: const Key(
                                              'thumb_timestamp_slider',
                                            ),
                                            min: 0,
                                            max: maxDuration,
                                            value: clampedScrub,
                                            onChanged: (v) =>
                                                setState(() => _scrubMs = v),
                                          ),
                                        ),
                                      ),
                                      Text(
                                        _formatMs(file.durationMs),
                                        style: DriveGlassTheme.tabularStyle
                                            .copyWith(
                                              fontSize: GlassType.caption,
                                              color: palette.textTertiary,
                                            ),
                                      ),
                                    ],
                                  );
                                  final extractButton = GlassPill(
                                    key: const Key('thumb_extract_frame'),
                                    chip: true,
                                    icon: Icons.camera_alt_outlined,
                                    label: _extracting
                                        ? 'Extracting…'
                                        : 'Extract',
                                    onTap:
                                        _extracting ||
                                            widget.onExtractFrameAt == null
                                        ? null
                                        : _extractAtScrub,
                                  );
                                  if (constraints.maxWidth < 360) {
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: <Widget>[
                                        sliderRow,
                                        const SizedBox(height: GlassSpace.xs),
                                        Align(
                                          alignment: Alignment.centerRight,
                                          child: extractButton,
                                        ),
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: <Widget>[
                                      Expanded(child: sliderRow),
                                      const SizedBox(width: GlassSpace.sm),
                                      extractButton,
                                    ],
                                  );
                                },
                              ),
                            ],
                            const SizedBox(height: GlassSpace.md),
                            // Custom image picker row
                            Container(
                              padding: const EdgeInsets.all(GlassSpace.md),
                              decoration: BoxDecoration(
                                color: palette.controlSurface,
                                borderRadius: BorderRadius.circular(
                                  GlassRadii.control,
                                ),
                                border: Border.all(
                                  color: palette.hairlineBorder,
                                  width: GlassControl.hairline,
                                ),
                              ),
                              child: Row(
                                children: <Widget>[
                                  Icon(
                                    Icons.image_outlined,
                                    size: 18,
                                    color: palette.textSecondary,
                                  ),
                                  const SizedBox(width: GlassSpace.smPlus),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          'Custom Image',
                                          style: TextStyle(
                                            fontSize: GlassType.callout,
                                            fontWeight: FontWeight.w600,
                                            color: palette.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          _selectedLabel ?? 'Pick any JPEG or PNG image from disk',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: GlassType.caption,
                                            color: palette.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: GlassSpace.sm),
                                  GlassPill(
                                    key: const Key('thumb_pick_image'),
                                    icon: Icons.folder_open_rounded,
                                    label: 'Choose Image…',
                                    onTap: widget.onPickCustomImage == null
                                        ? null
                                        : _pickCustomImage,
                                  ),
                                ],
                              ),
                            ),
                            if (_statusMessage != null) ...<Widget>[
                              const SizedBox(height: GlassSpace.sm),
                              Text(
                                _statusMessage!,
                                key: const Key('thumb_status_message'),
                                style: TextStyle(
                                  fontSize: GlassType.caption,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: GlassSpace.lg),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        GlassPill(
                          key: const Key('thumb_cancel'),
                          label: 'Cancel',
                          borderless: true,
                          onTap: widget.onClose,
                        ),
                        const SizedBox(width: GlassSpace.sm),
                        GlassPill(
                          key: const Key('thumb_apply'),
                          icon: Icons.check_rounded,
                          label: _applying ? 'Saving…' : 'Apply Thumbnail',
                          prominent: true,
                          onTap: _selectedImagePath == null || _applying
                              ? null
                              : _apply,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewImage(DriveGlassPalette palette) {
    final chosen = _selectedImagePath;
    if (chosen != null && chosen.isNotEmpty) {
      return Image.file(
        File(chosen),
        key: ValueKey<String>(chosen),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => ColoredBox(
          color: palette.cardInsetSurface,
          child: Center(
            child: Icon(
              Icons.broken_image_outlined,
              size: 28,
              color: palette.textTertiary,
            ),
          ),
        ),
      );
    }
    return ThumbnailImage(
      thumbsDirPath: widget.thumbsDirPath,
      videoId: widget.file.id,
      hasThumb: widget.file.hasThumb,
      isPortrait: widget.file.isPortrait,
      targetLogicalWidth: 216,
    );
  }

  Widget _buildQualityCard(DriveGlassPalette palette, double? score) {
    final pct = score == null ? null : (score.clamp(0.0, 1.0) * 100).round();
    final color = score == null
        ? palette.textTertiary
        : _scoreColor(palette, score);
    final grade = score == null ? 'Not scored' : _scoreGrade(score);

    return Semantics(
      label: score == null
          ? 'Thumbnail quality not scored'
          : 'Thumbnail quality score $pct percent, $grade',
      child: Container(
        key: const Key('thumb_quality_card'),
        padding: const EdgeInsets.all(GlassSpace.md),
        decoration: BoxDecoration(
          color: palette.controlSurface,
          borderRadius: BorderRadius.circular(GlassRadii.control),
          border: Border.all(
            color: palette.hairlineBorder,
            width: GlassControl.hairline,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  'QUALITY SCORE',
                  style: TextStyle(
                    fontSize: GlassType.micro,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                    color: palette.textTertiary,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xsPlus,
                    vertical: GlassSpace.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                  ),
                  child: Text(
                    grade,
                    style: TextStyle(
                      fontSize: GlassType.micro,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: GlassSpace.xsPlus),
            Text(
              pct == null ? '—' : '$pct / 100',
              key: const Key('thumb_quality_score_text'),
              style: DriveGlassTheme.tabularStyle.copyWith(
                fontFamily: DriveGlassTheme.displayFont,
                fontSize: GlassType.headline,
                fontWeight: FontWeight.w700,
                color: palette.textPrimary,
              ),
            ),
            if (score != null) ...<Widget>[
              const SizedBox(height: GlassSpace.xsPlus),
              ClipRRect(
                borderRadius: BorderRadius.circular(GlassRadii.pill),
                child: SizedBox(
                  height: 5,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      ColoredBox(color: palette.controlHoverSurface),
                      FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: score.clamp(0.0, 1.0),
                        child: ColoredBox(color: color),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (_reason != null && _reason!.isNotEmpty) ...<Widget>[
              const SizedBox(height: GlassSpace.xsPlus),
              Text(
                _reason!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: GlassType.caption,
                  color: palette.textSecondary,
                ),
              ),
            ],
            if (score == null && widget.onScoreCurrent != null) ...<Widget>[
              const SizedBox(height: GlassSpace.sm),
              GlassPill(
                key: const Key('thumb_score_now'),
                chip: true,
                icon: Icons.analytics_outlined,
                label: _scoring ? 'Scoring…' : 'Score Current',
                onTap: _scoring ? null : _scoreCurrent,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CandidateTile extends StatelessWidget {
  const _CandidateTile({
    super.key,
    required this.candidate,
    required this.selected,
    required this.palette,
    required this.timeLabel,
    required this.onTap,
  });

  final ThumbnailCandidateFrame candidate;
  final bool selected;
  final DriveGlassPalette palette;
  final String timeLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pct = (candidate.position * 100).round();
    final scorePct = candidate.score == null
        ? null
        : (candidate.score!.clamp(0.0, 1.0) * 100).round();
    return Semantics(
      button: true,
      selected: selected,
      label:
          'Candidate frame at $pct percent ($timeLabel)'
          '${scorePct != null ? ', quality $scorePct percent' : ''}'
          '${candidate.isBest ? ', recommended' : ''}',
      child: GlassPressable(
        onTap: onTap,
        pressScale: 0.97,
        builder: (context, hovered, _) => AnimatedContainer(
          duration: GlassMotion.fast,
          decoration: BoxDecoration(
            color: palette.cardInsetSurface,
            borderRadius: BorderRadius.circular(GlassRadii.small),
            border: Border.all(
              color: selected
                  ? palette.accent
                  : (hovered ? palette.strongHairline : palette.hairlineBorder),
              width: selected ? 1.8 : 0.75,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(GlassRadii.small - 1),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      if (candidate.imagePath != null)
                        Image.file(
                          File(candidate.imagePath!),
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => Center(
                            child: Icon(
                              Icons.movie_outlined,
                              size: 16,
                              color: palette.textTertiary,
                            ),
                          ),
                        )
                      else
                        Center(
                          child: Text(
                            '$pct%',
                            style: DriveGlassTheme.tabularStyle.copyWith(
                              fontSize: GlassType.caption,
                              fontWeight: FontWeight.w600,
                              color: palette.textTertiary,
                            ),
                          ),
                        ),
                      if (candidate.isBest)
                        Positioned(
                          top: 3,
                          left: 3,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: palette.statusGreen.withValues(alpha: 0.9),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'Best',
                              style: TextStyle(
                                fontSize: GlassType.micro,
                                fontWeight: FontWeight.w700,
                                color: palette.onFill(palette.statusGreen),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: GlassSpace.xs,
                    vertical: GlassSpace.xxs,
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          timeLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DriveGlassTheme.tabularStyle.copyWith(
                            fontSize: GlassType.micro,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                      if (scorePct != null)
                        Text(
                          '$scorePct',
                          style: DriveGlassTheme.tabularStyle.copyWith(
                            fontSize: GlassType.micro,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
