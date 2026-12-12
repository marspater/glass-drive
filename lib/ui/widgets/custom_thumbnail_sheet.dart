import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/drive_models.dart';
import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';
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
    if (widget.file.isVideo &&
        widget.initialCandidates.isEmpty &&
        widget.onSampleCandidates != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_sampleCandidates());
      });
    }
  }

  @override
  void didUpdateWidget(CustomThumbnailSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The host loads the stored score after the sheet opens.
    if (oldWidget.currentScore != widget.currentScore ||
        oldWidget.currentReason != widget.currentReason ||
        oldWidget.isBadQuality != widget.isBadQuality) {
      _score = widget.currentScore;
      _reason = widget.currentReason;
      _isBad = widget.isBadQuality;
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

  /// The default button: apply the chosen frame, if there is one.
  void _submit() {
    if (_selectedImagePath == null || _applying) return;
    unawaited(_apply());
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
    final reduced = MotionScope.isReduced(context);
    final file = widget.file;
    final score = _score;
    final hasDuration = file.isVideo && file.durationMs > 0;
    final maxDuration = hasDuration ? file.durationMs.toDouble() : 1000.0;
    final clampedScrub = _scrubMs.clamp(0.0, maxDuration);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
        // Return is the sheet's default button: choose the frame.
        const SingleActivator(LogicalKeyboardKey.enter): _submit,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _submit,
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
                              Semantics(
                                header: true,
                                child: Text(
                                  'Choose Thumbnail',
                                  style: GlassText.title(
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(height: GlassSpace.xxs),
                              Text(
                                file.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GlassText.callout(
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
                          action: true,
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
                                final preview = ClipPath(
                                  clipper: ShapeBorderClipper(
                                    shape: RoundedSuperellipseBorder(
                                      borderRadius: BorderRadius.circular(
                                        GlassRadii.menu,
                                      ),
                                    ),
                                  ),
                                  child: AspectRatio(
                                    aspectRatio: 16 / 9,
                                    child: AnimatedSwitcher(
                                      duration: reduced
                                          ? Duration.zero
                                          : GlassMotion.fast,
                                      child: _buildPreviewImage(palette),
                                    ),
                                  ),
                                );
                                final qualityCard = _buildQualityCard(
                                  palette,
                                  score,
                                  reduced,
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
                            // 5-frame candidate strip: an image has no frames
                            if (widget.file.isVideo) ...<Widget>[
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Text(
                                      'CANDIDATE FRAMES',
                                      style: GlassText.overline(
                                        color: palette.textTertiary,
                                      ),
                                    ),
                                  ),
                                  if (widget.onSampleCandidates != null)
                                    GlassPill(
                                      key: const Key('thumb_sample_frames'),
                                      chip: true,
                                      action: true,
                                      icon: Icons.auto_awesome_rounded,
                                      label: _sampling
                                          ? 'Sampling…'
                                          : 'Sample 5 Frames',
                                      onTap: _sampling
                                          ? null
                                          : _sampleCandidates,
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
                                        sampling: _sampling,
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
                            ],
                            if (hasDuration) ...<Widget>[
                              const SizedBox(height: GlassSpace.lg),
                              Text(
                                'TIMESTAMP SCRUBBER',
                                style: GlassText.overline(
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
                                        style: GlassText.calloutStrong(
                                          color: palette.textPrimary,
                                          tabular: true,
                                        ),
                                      ),
                                      Expanded(
                                        child: GlassSlider(
                                          key: const Key(
                                            'thumb_timestamp_slider',
                                          ),
                                          semanticLabel:
                                              'Video timestamp scrubber',
                                          semanticFormatterCallback: (v) =>
                                              _formatMs(v.round()),
                                          min: 0,
                                          max: maxDuration,
                                          value: clampedScrub,
                                          onChanged: (v) =>
                                              setState(() => _scrubMs = v),
                                        ),
                                      ),
                                      Text(
                                        _formatMs(file.durationMs),
                                        style: GlassText.caption(
                                          color: palette.textTertiary,
                                          tabular: true,
                                        ),
                                      ),
                                    ],
                                  );
                                  final extractButton = GlassPill(
                                    key: const Key('thumb_extract_frame'),
                                    chip: true,
                                    action: true,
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
                                  ExcludeSemantics(
                                    child: Icon(
                                      Icons.image_outlined,
                                      size: 18,
                                      color: palette.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(width: GlassSpace.smPlus),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          'Custom Image',
                                          style: GlassText.calloutStrong(
                                            color: palette.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          _selectedLabel ?? 'Pick a JPEG, PNG or HEIC image under 20 MB',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GlassText.caption(
                                            color: palette.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: GlassSpace.sm),
                                  GlassPill(
                                    key: const Key('thumb_pick_image'),
                                    action: true,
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
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  _statusMessage!,
                                  key: const Key('thumb_status_message'),
                                  style: GlassText.caption(
                                    color: palette.textSecondary,
                                  ),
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
                          action: true,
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
        cacheWidth: 1280, // a picked photo can be 50MP; decode preview-sized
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
      key: const ValueKey<String>('current_thumb'),
      thumbsDirPath: widget.thumbsDirPath,
      videoId: widget.file.id,
      hasThumb: widget.file.hasThumb,
      isPortrait: widget.file.isPortrait,
      targetLogicalWidth: 216,
    );
  }

  Widget _buildQualityCard(
    DriveGlassPalette palette,
    double? score,
    bool reduced,
  ) {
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
                  style: GlassText.overline(color: palette.textTertiary),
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
                  child: Text(grade, style: GlassText.micro(color: color)),
                ),
              ],
            ),
            const SizedBox(height: GlassSpace.xsPlus),
            Text(
              pct == null ? '—' : '$pct / 100',
              key: const Key('thumb_quality_score_text'),
              style: GlassText.headline(
                color: palette.textPrimary,
                weight: FontWeight.w700,
                tabular: true,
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
                      TweenAnimationBuilder<double>(
                        tween: Tween<double>(end: score.clamp(0.0, 1.0)),
                        duration: reduced ? Duration.zero : GlassMotion.slow,
                        curve: GlassMotion.standard,
                        builder: (context, value, _) => FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: value,
                          child: AnimatedContainer(
                            duration: reduced
                                ? Duration.zero
                                : GlassMotion.base,
                            color: color,
                          ),
                        ),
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
                style: GlassText.caption(color: palette.textSecondary),
              ),
            ],
            if (score == null && widget.onScoreCurrent != null) ...<Widget>[
              const SizedBox(height: GlassSpace.sm),
              GlassPill(
                key: const Key('thumb_score_now'),
                chip: true,
                action: true,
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
    required this.sampling,
    required this.palette,
    required this.timeLabel,
    required this.onTap,
  });

  final ThumbnailCandidateFrame candidate;
  final bool selected;
  final bool sampling;
  final DriveGlassPalette palette;
  final String timeLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final reduced = MotionScope.isReduced(context);
    final pct = (candidate.position * 100).round();
    final scorePct = candidate.score == null
        ? null
        : (candidate.score!.clamp(0.0, 1.0) * 100).round();
    return GlassPressable(
      onTap: onTap,
      pressScale: 0.97,
      borderRadius: GlassRadii.small,
      selected: selected,
      excludeChildSemantics: true,
      semanticLabel:
          'Candidate frame at $pct percent ($timeLabel)'
          '${scorePct != null ? ', quality $scorePct percent' : ''}'
          '${candidate.isBest ? ', recommended' : ''}',
      builder: (context, hovered, _) => AnimatedContainer(
        duration: reduced ? Duration.zero : GlassMotion.fast,
        decoration: BoxDecoration(
          color: palette.cardInsetSurface,
          borderRadius: BorderRadius.circular(GlassRadii.small),
          border: Border.all(
            color: selected
                ? palette.accent
                : (hovered ? palette.strongHairline : palette.hairlineBorder),
            width: selected ? GlassControl.focusedField : GlassControl.hairline,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(
            GlassRadii.inner(GlassRadii.small, GlassSpace.xxs),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    if (candidate.imagePath != null) ...<Widget>[
                      const GlassShimmerBox(),
                      Image.file(
                        File(candidate.imagePath!),
                        fit: BoxFit.cover,
                        cacheWidth: 640,
                        frameBuilder: (context, child, frame, syncLoaded) {
                          if (syncLoaded || reduced) return child;
                          return AnimatedOpacity(
                            opacity: frame == null ? 0.0 : 1.0,
                            duration: GlassMotion.fast,
                            curve: GlassMotion.standard,
                            child: child,
                          );
                        },
                        errorBuilder: (_, _, _) => ColoredBox(
                          color: palette.cardInsetSurface,
                          child: Center(
                            child: Icon(
                              Icons.movie_outlined,
                              size: 16,
                              color: palette.textTertiary,
                            ),
                          ),
                        ),
                      ),
                    ] else ...<Widget>[
                      if (sampling) const GlassShimmerBox(),
                      Center(
                        child: Text(
                          '$pct%',
                          style: GlassText.captionStrong(
                            color: palette.textTertiary,
                            tabular: true,
                          ),
                        ),
                      ),
                    ],
                    if (candidate.isBest)
                      Positioned(
                        top: GlassSpace.xs,
                        left: GlassSpace.xs,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: GlassSpace.xs,
                            vertical: GlassSpace.xxs,
                          ),
                          decoration: BoxDecoration(
                            color: palette.statusGreen.withValues(alpha: 0.9),
                            borderRadius: BorderRadius.circular(
                              GlassRadii.badge,
                            ),
                          ),
                          child: Text(
                            'Best',
                            style: GlassText.micro(
                              color: palette.onFill(palette.statusGreen),
                              weight: FontWeight.w700,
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
                        style: GlassText.micro(
                          color: palette.textSecondary,
                          weight: FontWeight.w500,
                          tabular: true,
                        ),
                      ),
                    ),
                    if (scorePct != null)
                      Text(
                        '$scorePct',
                        style: GlassText.micro(
                          color: palette.textPrimary,
                          tabular: true,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
