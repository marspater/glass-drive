import 'package:material_ui/material_ui.dart';

import '../../core/platform/host_platform_bridge.dart';
import '../theme/drive_glass_theme.dart';
import 'glass_controls.dart';
import 'motion_scope.dart';

enum ShareRole {
  viewer('Viewer'),
  commenter('Commenter'),
  editor('Editor');

  const ShareRole(this.label);
  final String label;
}

class SharePerson {
  const SharePerson({
    required this.id,
    required this.name,
    this.email,
    this.role = ShareRole.viewer,
    this.isOwner = false,
    this.roleLabel,
  });

  final String id;
  final String name;
  final String? email;
  final ShareRole role;
  final bool isOwner;

  /// Drive's own role name, shown when it is none of [ShareRole].
  final String? roleLabel;
}

/// People with access, Copy link, and add-a-person. The owner has no remove
/// control. Nothing here deletes files.
class ShareSheet extends StatefulWidget {
  const ShareSheet({
    super.key,
    required this.hostBridge,
    required this.itemName,
    required this.people,
    required this.onAddPerson,
    required this.onRemove,
    required this.onClose,
    this.linkUrl,
    this.onCopyLink,
    this.busy = false,
  });

  final HostPlatformBridge hostBridge;
  final String itemName;
  final List<SharePerson> people;
  final String? linkUrl;
  final VoidCallback? onCopyLink;
  final bool busy;
  final void Function(String email, ShareRole role, bool notify) onAddPerson;
  final ValueChanged<String> onRemove;
  final VoidCallback onClose;

  @override
  State<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<ShareSheet> {
  final TextEditingController _email = TextEditingController();
  ShareRole _role = ShareRole.viewer;
  bool _notify = true;
  String? _pendingEmail;

  @override
  void didUpdateWidget(covariant ShareSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The add succeeded once its address shows up; a failed add keeps it typed.
    final pending = _pendingEmail;
    bool listed(List<SharePerson> people) =>
        people.any((p) => p.email?.toLowerCase() == pending?.toLowerCase());
    if (pending != null && listed(widget.people) && !listed(oldWidget.people)) {
      _pendingEmail = null;
      if (_email.text.trim() == pending) _email.clear();
    }
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  bool get _valid {
    final v = _email.text.trim();
    return v.contains('@') && !v.startsWith('@') && !v.endsWith('@');
  }

  void _add() {
    if (!_valid || widget.busy) return;
    _pendingEmail = _email.text.trim();
    widget.onAddPerson(_pendingEmail!, _role, _notify);
  }

  Widget _rolePicker(Key key, ShareRole value, ValueChanged<ShareRole> pick) =>
      Semantics(
        button: true,
        label: 'Share role: ${value.label}',
        child: PopupMenuButton<ShareRole>(
          key: key,
          tooltip: 'Role',
          borderRadius: BorderRadius.circular(GlassRadii.pill),
          onSelected: pick,
          itemBuilder: (context) {
            final palette = DriveGlassPalette.of(context);
            return <PopupMenuEntry<ShareRole>>[
              for (final r in ShareRole.values)
                PopupMenuItem<ShareRole>(
                  value: r,
                  height: GlassControl.height,
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: GlassSpace.lgPlus,
                        child: r == value
                            ? Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: palette.accent,
                              )
                            : null,
                      ),
                      Text(
                        r.label,
                        style: GlassText.body(color: palette.textPrimary),
                      ),
                    ],
                  ),
                ),
            ];
          },
          child: GlassPill(
            chip: true,
            staticLabel: true,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Builder(
                  builder: (context) => Text(
                    value.label,
                    style: GlassText.body(
                      color: DriveGlassPalette.of(context).textPrimary,
                    ),
                  ),
                ),
                const Icon(Icons.keyboard_arrow_down_rounded),
              ],
            ),
          ),
        ),
      );

  Widget _buildPeopleSkeleton() {
    return Semantics(
      liveRegion: true,
      label: 'Loading people with access',
      child: Column(
        key: const Key('share_people_skeleton'),
        children: <Widget>[
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: GlassSpace.xs),
              child: Row(
                children: <Widget>[
                  GlassShimmerBox(
                    width: 28,
                    height: 28,
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                  ),
                  const SizedBox(width: GlassSpace.smPlus),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        GlassShimmerBox(
                          width: i.isEven ? 120 : 96,
                          height: 12,
                          borderRadius: BorderRadius.circular(GlassRadii.badge),
                        ),
                        const SizedBox(height: GlassSpace.xs),
                        GlassShimmerBox(
                          width: i.isEven ? 168 : 140,
                          height: 10,
                          borderRadius: BorderRadius.circular(GlassRadii.badge),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  GlassShimmerBox(
                    width: 52,
                    height: 18,
                    borderRadius: BorderRadius.circular(GlassRadii.pill),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = DriveGlassPalette.of(context);
    final reduced = MotionScope.isReduced(context);
    final emailText = _email.text.trim();
    final showEmailHint = emailText.isNotEmpty && !_valid;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460, maxHeight: 600),
      child: GlassSurface(
        key: const Key('share_sheet'),
        hostBridge: widget.hostBridge,
        variant: GlassVariant.sheet,
        elevated: true,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(GlassSpace.lgPlus),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'Share "${widget.itemName}"',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GlassText.title(color: palette.textPrimary),
                      ),
                    ),
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  GlassPill(
                    key: const Key('share_copy_link'),
                    icon: Icons.link_rounded,
                    label: 'Copy link',
                    action: true,
                    onTap: widget.linkUrl == null ? null : widget.onCopyLink,
                  ),
                ],
              ),
              const SizedBox(height: GlassSpace.md),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: AnimatedSwitcher(
                    duration: reduced ? Duration.zero : GlassMotion.fast,
                    // Both children are top-aligned in the scroll view: the
                    // default centred stack shrinks the list while the
                    // skeleton is still leaving.
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.topLeft,
                      children: <Widget>[...previous, ?current],
                    ),
                    child: widget.busy && widget.people.isEmpty
                        ? _buildPeopleSkeleton()
                        : Column(
                            key: const ValueKey<String>('share_people_list'),
                            children: <Widget>[
                              if (widget.busy) ...<Widget>[
                                Semantics(
                                  liveRegion: true,
                                  label: 'Updating sharing permissions',
                                  child: SheenProgressBar(
                                    progress: null,
                                    color: palette.accent,
                                    trackColor: palette.controlSurface,
                                    height: 3,
                                  ),
                                ),
                                const SizedBox(height: GlassSpace.sm),
                              ],
                              for (final p in widget.people)
                                Padding(
                                  key: Key('share_person_${p.id}'),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: GlassSpace.xs,
                                  ),
                                  child: Row(
                                    children: <Widget>[
                                      ExcludeSemantics(
                                        child: Icon(
                                          Icons.account_circle_rounded,
                                          size: 28,
                                          color: palette.textTertiary,
                                        ),
                                      ),
                                      const SizedBox(width: GlassSpace.smPlus),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Text(
                                              p.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: GlassText.callout(
                                                color: palette.textPrimary,
                                              ),
                                            ),
                                            if (p.email != null)
                                              Text(
                                                p.email!,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: GlassText.callout(
                                                  color: palette.textTertiary,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      if (p.isOwner)
                                        Text(
                                          'Owner',
                                          style: GlassText.callout(
                                            color: palette.textSecondary,
                                          ),
                                        )
                                      else ...<Widget>[
                                        Text(
                                          p.roleLabel ?? p.role.label,
                                          style: GlassText.callout(
                                            color: palette.textSecondary,
                                          ),
                                        ),
                                        const SizedBox(width: GlassSpace.xs),
                                        GlassPill(
                                          key: Key('share_remove_${p.id}'),
                                          chip: true,
                                          borderless: true,
                                          action: true,
                                          icon: Icons
                                              .remove_circle_outline_rounded,
                                          tooltip: 'Remove access',
                                          semanticLabel:
                                              'Remove access for ${p.name}',
                                          onTap: widget.busy
                                              ? null
                                              : () => widget.onRemove(p.id),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                ),
              ),
              Container(
                height: GlassControl.hairline,
                margin: const EdgeInsets.symmetric(vertical: GlassSpace.md),
                color: palette.hairlineBorder,
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Semantics(
                      label: 'Add people by email',
                      child: GlassFieldBox(
                        child: TextField(
                          key: const Key('share_email_field'),
                          controller: _email,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) => _add(),
                          cursorColor: palette.accent,
                          style: GlassText.callout(color: palette.textPrimary),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'Add people by email',
                            hintStyle: GlassText.callout(
                              color: palette.textTertiary,
                            ),
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: GlassSpace.sm),
                  _rolePicker(
                    const Key('share_role_picker'),
                    _role,
                    (r) => setState(() => _role = r),
                  ),
                ],
              ),
              if (showEmailHint) ...<Widget>[
                const SizedBox(height: GlassSpace.xs),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    'Enter a valid email address.',
                    style: GlassText.caption(color: palette.statusAmber),
                  ),
                ),
              ],
              const SizedBox(height: GlassSpace.sm),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: GlassSpace.sm,
                runSpacing: GlassSpace.sm,
                children: <Widget>[
                  GlassPill(
                    checked: _notify,
                    key: const Key('share_notify'),
                    chip: true,
                    borderless: true,
                    action: true,
                    onTap: () => setState(() => _notify = !_notify),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        IgnorePointer(
                          child: ExcludeSemantics(
                            child: GlassCheckbox(
                              value: _notify,
                              onChanged: (_) {},
                              focusable: false,
                            ),
                          ),
                        ),
                        const SizedBox(width: GlassSpace.sm),
                        Text(
                          'Notify people',
                          style: GlassText.callout(color: palette.textPrimary),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      GlassPill(
                        key: const Key('share_done'),
                        label: 'Done',
                        borderless: true,
                        action: true,
                        onTap: widget.onClose,
                      ),
                      const SizedBox(width: GlassSpace.sm),
                      GlassPill(
                        key: const Key('share_add'),
                        label: 'Add',
                        prominent: true,
                        onTap: _valid && !widget.busy ? _add : null,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
