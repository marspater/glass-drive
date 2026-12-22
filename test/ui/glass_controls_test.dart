import 'dart:ui' show ColorSpace;

import 'package:drive_glass/core/platform/liquid_glass.dart';
import 'package:drive_glass/ui/theme/drive_glass_theme.dart';
import 'package:drive_glass/ui/widgets/glass_controls.dart';
import 'package:drive_glass/ui/widgets/motion_scope.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget host(Widget child) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: const Color(0xFF007AFF),
  ),
  home: Scaffold(body: Center(child: child)),
);

/// [host] under a live Reduce Motion setting.
Widget motionHost(Widget child, {required bool reduced}) => MaterialApp(
  theme: DriveGlassTheme.build(
    brightness: Brightness.dark,
    accentColor: const Color(0xFF007AFF),
  ),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: MotionScope(
      child: Scaffold(body: Center(child: child)),
    ),
  ),
);

const _segments = <GlassSegmentOption<int>>[
  GlassSegmentOption(value: 0, label: 'A', key: Key('s0')),
  GlassSegmentOption(value: 1, label: 'B', key: Key('s1')),
  GlassSegmentOption(value: 2, label: 'C', key: Key('s2')),
];

bool hasPrimaryFocusIn(Key key) => find
    .descendant(
      of: find.byKey(key),
      matching: find.byElementPredicate(
        (e) => e == FocusManager.instance.primaryFocus?.context,
      ),
    )
    .evaluate()
    .isNotEmpty;

Finder focusRingPaint(Finder of) => find.descendant(
  of: of,
  matching: find.byWidgetPredicate(
    (w) => w is CustomPaint && w.foregroundPainter != null,
  ),
);

double opacityOf(WidgetTester tester, Key key) {
  final dimmed = find.descendant(
    of: find.byKey(key),
    matching: find.byType(Opacity),
  );
  if (dimmed.evaluate().isNotEmpty) {
    return tester.widget<Opacity>(dimmed.first).opacity;
  }
  final dropdown = find.descendant(
    of: find.byKey(key),
    matching: find.byType(DropdownButton<int>),
  );
  if (dropdown.evaluate().isNotEmpty) {
    return tester.widget<DropdownButton<int>>(dropdown.first).style?.color?.a ??
        1.0;
  }
  final textStyle = find.descendant(
    of: find.byKey(key),
    matching: find.byType(DefaultTextStyle),
  );
  if (textStyle.evaluate().isNotEmpty) {
    return tester.widget<DefaultTextStyle>(textStyle.first).style.color?.a ??
        1.0;
  }
  return 1.0;
}

void main() {
  testWidgets('only real actions dim when they have no onTap', (tester) async {
    await tester.pumpWidget(
      host(
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            GlassPill(key: Key('label'), label: 'Static', staticLabel: true),
            GlassPill(key: Key('action'), label: 'Action', action: true),
            GlassPill(key: Key('default'), label: 'Default'),
            GlassPill(key: Key('prominent'), label: 'Go', prominent: true),
          ],
        ),
      ),
    );
    expect(opacityOf(tester, const Key('label')), 1.0);
    expect(opacityOf(tester, const Key('action')), 0.45);
    expect(
      opacityOf(tester, const Key('default')),
      0.45,
      reason: 'pills are actions unless they opt out with staticLabel',
    );
    expect(opacityOf(tester, const Key('prominent')), 0.45);
  });

  testWidgets('a disabled action is still announced as a disabled button', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(const GlassPill(key: Key('a'), label: 'Action', action: true)),
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('a')),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.button == true &&
              w.properties.enabled == false,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('buttons keep the arrow cursor', (tester) async {
    await tester.pumpWidget(
      host(GlassPill(key: const Key('p'), label: 'Go', onTap: () {})),
    );
    final regions = tester
        .widgetList<MouseRegion>(
          find.descendant(
            of: find.byKey(const Key('p')),
            matching: find.byType(MouseRegion),
          ),
        )
        .map((r) => r.cursor);
    expect(regions, contains(SystemMouseCursors.basic));
    expect(regions, isNot(contains(SystemMouseCursors.click)));
  });

  testWidgets('a static label is not announced as a button', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      host(const GlassPill(label: 'Static', staticLabel: true)),
    );
    final node = tester.getSemantics(find.text('Static'));
    expect(node, isSemantics(isButton: false));
    handle.dispose();
  });

  testWidgets('an explicit inactive pill reads as not selected', (
    tester,
  ) async {
    Widget pillWith(bool? active) => GlassPill(
      key: const Key('p'),
      label: 'Tab',
      active: active,
      onTap: () {},
    );
    Semantics semanticsOf() => tester.widget<Semantics>(
      find
          .descendant(
            of: find.byKey(const Key('p')),
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.button == true,
            ),
          )
          .first,
    );
    await tester.pumpWidget(host(pillWith(false)));
    expect(semanticsOf().properties.selected, isFalse);
    await tester.pumpWidget(host(pillWith(true)));
    expect(semanticsOf().properties.selected, isTrue);
    await tester.pumpWidget(host(pillWith(null)));
    expect(semanticsOf().properties.selected, isNull, reason: 'plain button');
  });

  testWidgets('segmented arrows select and move focus with the selection', (
    tester,
  ) async {
    var selected = 0;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => SizedBox(
            width: 300,
            child: GlassSegmentedControl<int>(
              options: const <GlassSegmentOption<int>>[
                GlassSegmentOption(value: 0, label: 'A', key: Key('s0')),
                GlassSegmentOption(value: 1, label: 'B', key: Key('s1')),
                GlassSegmentOption(value: 2, label: 'C', key: Key('s2')),
              ],
              selected: selected,
              onChanged: (v) => setState(() => selected = v),
            ),
          ),
        ),
      ),
    );
    bool focused(String key) => find
        .descendant(
          of: find.byKey(Key(key)),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Focus &&
                w.focusNode != null &&
                w.focusNode == FocusManager.instance.primaryFocus,
          ),
        )
        .evaluate()
        .isNotEmpty;

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(focused('s0'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(selected, 1);
    expect(focused('s1'), isTrue, reason: 'focus follows the selection');
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pump();
    expect(selected, 2);
    expect(focused('s2'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(selected, 0, reason: 'wraps around');
    expect(focused('s0'), isTrue);
  });

  testWidgets('a compact segmented control slides one equal-width highlight', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        GlassSegmentedControl<int>(
          expand: false,
          options: const <GlassSegmentOption<int>>[
            GlassSegmentOption(value: 0, label: 'Short', key: Key('a')),
            GlassSegmentOption(value: 1, label: 'Much longer', key: Key('b')),
          ],
          selected: 1,
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.byType(AnimatedAlign), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('a'))).width,
      tester.getSize(find.byKey(const Key('b'))).width,
    );
  });

  testWidgets('a hovered segment gets one full-slot surface, never a capsule '
      'inside the selection', (tester) async {
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 300,
          child: GlassSegmentedControl<int>(
            options: const <GlassSegmentOption<int>>[
              GlassSegmentOption(value: 0, label: 'A', key: Key('s0')),
              GlassSegmentOption(value: 1, label: 'B', key: Key('s1')),
            ],
            selected: 1,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    // Every pill surface stays clear: the control owns both highlights.
    bool pillsClear() => tester
        .widgetList<AnimatedContainer>(
          find.descendant(
            of: find.byType(GlassPill),
            matching: find.byType(AnimatedContainer),
          ),
        )
        .every((c) {
          final d = c.decoration! as ShapeDecoration;
          final side = switch (d.shape) {
            final RoundedSuperellipseBorder b => b.side,
            final StadiumBorder b => b.side,
            _ => BorderSide.none,
          };
          return (d.gradient! as LinearGradient).colors.every(
                (c) => c.a == 0,
              ) &&
              side.color.a == 0;
        });
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);

    await mouse.addPointer(
      location: tester.getCenter(find.byKey(const Key('s1'))),
    );
    await tester.pumpAndSettle();
    expect(pillsClear(), isTrue, reason: 'selected + hovered');
    expect(find.byKey(const Key('glass_segment_hover')), findsNothing);

    await mouse.moveTo(tester.getCenter(find.byKey(const Key('s0'))));
    await tester.pumpAndSettle();
    expect(pillsClear(), isTrue, reason: 'unselected + hovered');
    final hover = find.byKey(const Key('glass_segment_hover'));
    expect(hover, findsOneWidget);
    expect(tester.getSize(hover), tester.getSize(find.byKey(const Key('s0'))));
  });

  testWidgets('a modal keeps one backdrop filter and no fading layer', (
    tester,
  ) async {
    Widget at(Widget? modal) =>
        host(SizedBox.expand(child: GlassModalHost(modal: modal)));
    await tester.pumpWidget(at(null));
    await tester.pumpWidget(
      at(GlassModalScrim(onDismiss: () {}, child: const SizedBox())),
    );
    final blur = find.byType(BackdropFilter);
    final seen = <String>{};
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      seen.add('${tester.widget<BackdropFilter>(blur).filter}');
    }
    expect(
      seen.length,
      1,
      reason: 'a per-frame sigma allocates a backdrop layer every frame',
    );
    expect(
      find.ancestor(
        of: blur,
        matching: find.descendant(
          of: find.byType(GlassModalHost),
          matching: find.byType(FadeTransition),
        ),
      ),
      findsNothing,
      reason: 'a blur inside a fading layer sees nothing and pops in late',
    );
    await tester.pumpAndSettle();
  });

  testWidgets('a closing modal plays the exit scale', (tester) async {
    Widget at(Widget? modal) =>
        host(SizedBox.expand(child: GlassModalHost(modal: modal)));
    // The scrim scales the dialog; the host only fades the whole modal.
    final modal = GlassModalScrim(
      key: const Key('scrim'),
      onDismiss: () {},
      child: const SizedBox(key: Key('m'), width: 100, height: 100),
    );
    await tester.pumpWidget(at(modal));
    await tester.pumpAndSettle();
    await tester.pumpWidget(at(null));
    await tester.pump(GlassMotion.baseDuration ~/ 2);
    final scale = tester
        .widget<Transform>(
          find
              .ancestor(
                of: find.byKey(const Key('m')),
                matching: find.byType(Transform),
              )
              .first,
        )
        .transform
        .entry(0, 0); // x scale; getMaxScaleOnAxis would see z = 1
    expect(scale, inExclusiveRange(GlassMotion.exitScale, 1.0));
    expect(
      scale,
      greaterThan(GlassMotion.enterScale + 0.04),
      reason: 'exits toward exitScale, not back along the enter spring',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('m')), findsNothing);
  });

  testWidgets('switch, slider and dropdown are labelled controls', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var on = false;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => SizedBox(
            width: 240,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                GlassSwitch(
                  key: const Key('sw'),
                  value: on,
                  semanticLabel: 'Wi-Fi only',
                  onChanged: (v) => setState(() => on = v),
                ),
                GlassSlider(
                  value: 0.5,
                  semanticLabel: 'Cache size',
                  onChanged: (_) {},
                ),
                GlassDropdown<int>(
                  value: 1,
                  semanticLabel: 'Quality',
                  items: const <DropdownMenuItem<int>>[
                    DropdownMenuItem(value: 1, child: Text('High')),
                    DropdownMenuItem(value: 2, child: Text('Low')),
                  ],
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.bySemanticsLabel('Wi-Fi only'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Cache size')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Quality')), findsOneWidget);
    final sw = tester.getSemantics(find.bySemanticsLabel('Wi-Fi only'));
    expect(sw, isSemantics(hasToggledState: true, isToggled: false));

    // Keyboard: Tab focuses the switch, Space flips it.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(on, isTrue);
    handle.dispose();
  });

  test('High Contrast strengthens focus and hover tints', () {
    const accent = Color(0xFF007AFF);
    for (final b in Brightness.values) {
      final normal = DriveGlassTheme.build(brightness: b, accentColor: accent);
      final hc = DriveGlassTheme.build(
        brightness: b,
        accentColor: accent,
        highContrast: true,
      );
      expect(hc.focusColor.a, greaterThan(normal.focusColor.a));
      expect(hc.hoverColor, isNot(normal.hoverColor));
      final p = hc.extension<DriveGlassPalette>()!;
      expect(p.focusHalo(highContrast: true).a, 1.0);
    }
  });

  testWidgets('segmented control is one Tab stop and arrows step from focus', (
    tester,
  ) async {
    var selected = 2;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) => Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SizedBox(
                width: 300,
                child: GlassSegmentedControl<int>(
                  options: _segments,
                  selected: selected,
                  onChanged: (v) => setState(() => selected = v),
                ),
              ),
              GlassPill(key: const Key('after'), label: 'After', onTap: () {}),
            ],
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      hasPrimaryFocusIn(const Key('s2')),
      isTrue,
      reason: 'Tab lands on the selected segment, not the first',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(selected, 1, reason: 'steps from C, not from A');
    expect(hasPrimaryFocusIn(const Key('s1')), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      hasPrimaryFocusIn(const Key('after')),
      isTrue,
      reason: 'the other segments are not Tab stops',
    );

    // Focus on a segment that is not selected: arrows step from it.
    tester
        .widget<Focus>(
          find
              .descendant(
                of: find.byKey(const Key('s0')),
                matching: find.byWidgetPredicate(
                  (w) => w is Focus && w.focusNode != null,
                ),
              )
              .first,
        )
        .focusNode!
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(selected, 1, reason: 'A + 1, not B + 1');
    expect(hasPrimaryFocusIn(const Key('s1')), isTrue);
  });

  testWidgets('segmented control survives losing a segment', (tester) async {
    Widget at(List<GlassSegmentOption<int>> options) => host(
      SizedBox(
        width: 300,
        child: GlassSegmentedControl<int>(
          options: options,
          selected: 0,
          onChanged: (_) {},
        ),
      ),
    );
    await tester.pumpWidget(at(_segments));
    await tester.pumpWidget(at(_segments.sublist(0, 2)));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('s2')), findsNothing);
  });

  testWidgets('switch and checkbox focus rings sit outside the accent fill', (
    tester,
  ) async {
    const accent = Color(0xFF007AFF);
    for (final control in <Widget>[
      GlassSwitch(value: true, semanticLabel: 'On', onChanged: (_) {}),
      GlassCheckbox(value: true, semanticLabel: 'On', onChanged: (_) {}),
    ]) {
      await tester.pumpWidget(host(control));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final paint = focusRingPaint(find.byWidget(control));
      expect(paint, findsOneWidget);
      final size = tester.getSize(paint);
      expect(
        tester.renderObject(paint),
        paints..path(
          color: accent,
          // Just outside the control's left edge, mid-height.
          includes: <Offset>[Offset(-1.5, size.height / 2)],
        ),
        reason: '${control.runtimeType} ring must clear the accent fill',
      );
    }
  });

  testWidgets('Reduce Motion mid-run settles switch, highlight and modal', (
    tester,
  ) async {
    Widget at({required bool on, required bool reduced, Widget? modal}) =>
        motionHost(
          SizedBox(
            width: 300,
            height: 300,
            child: Stack(
              children: <Widget>[
                Column(
                  children: <Widget>[
                    GlassSwitch(
                      value: on,
                      semanticLabel: 'S',
                      onChanged: (_) {},
                    ),
                    GlassSegmentedControl<int>(
                      options: _segments,
                      selected: on ? 2 : 0,
                      onChanged: (_) {},
                    ),
                  ],
                ),
                Positioned.fill(child: GlassModalHost(modal: modal)),
              ],
            ),
          ),
          reduced: reduced,
        );
    final modal = GlassModalScrim(
      onDismiss: () {},
      child: const SizedBox(key: Key('m'), width: 50, height: 50),
    );
    // The host publishes the dialog's opacity as a fade scope its glass
    // surfaces read; the dialog itself is never wrapped in an opacity layer.
    double modalOpacity() => tester
        .widget<GlassFadeScope>(
          find
              .ancestor(
                of: find.byKey(const Key('m')),
                matching: find.byType(GlassFadeScope),
              )
              .first,
        )
        .content;

    await tester.pumpWidget(at(on: false, reduced: false));
    await tester.pumpWidget(at(on: true, reduced: false, modal: modal));
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.hasRunningAnimations, isTrue);
    expect(modalOpacity(), lessThan(1.0));

    await tester.pumpWidget(at(on: true, reduced: true, modal: modal));
    expect(
      find.descendant(
        of: find.byType(GlassSwitch),
        matching: find.byWidgetPredicate(
          (w) => w is Align && w.alignment == Alignment.centerRight,
        ),
      ),
      findsOneWidget,
      reason: 'switch thumb at its target',
    );
    expect(
      find.descendant(
        of: find.byType(GlassSegmentedControl<int>),
        matching: find.byWidgetPredicate(
          (w) => w is Align && w.alignment == const Alignment(1, 0),
        ),
      ),
      findsOneWidget,
      reason: 'segmented highlight on the last segment',
    );
    expect(modalOpacity(), 1.0, reason: 'entering modal snaps in');

    // Exit: close normally, then Reduce Motion turns on mid-exit.
    await tester.pumpWidget(at(on: true, reduced: false, modal: modal));
    await tester.pumpAndSettle();
    await tester.pumpWidget(at(on: true, reduced: false));
    await tester.pump(const Duration(milliseconds: 40));
    expect(modalOpacity(), greaterThan(0.0));
    await tester.pumpWidget(at(on: true, reduced: true));
    if (find.byKey(const Key('m')).evaluate().isNotEmpty) {
      expect(modalOpacity(), 0.0, reason: 'exiting modal snaps out');
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('m')), findsNothing);
  });

  testWidgets('slider ring follows the highlight mode, not only focus', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 200,
          child: GlassSlider(
            key: const Key('sl'),
            value: 0.5,
            semanticLabel: 'Volume',
            focusNode: node,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.tapAt(const Offset(5, 5)); // touch pointer: touch mode
    node.requestFocus();
    await tester.pump();
    expect(FocusManager.instance.highlightMode, FocusHighlightMode.touch);
    expect(focusRingPaint(find.byKey(const Key('sl'))), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(
      focusRingPaint(find.byKey(const Key('sl'))),
      findsOneWidget,
      reason: 'a key press shows the ring without any other rebuild',
    );
  });

  testWidgets('a disabled dropdown is dimmed', (tester) async {
    Widget at(ValueChanged<int?>? onChanged) => host(
      SizedBox(
        width: 200,
        child: GlassDropdown<int>(
          key: const Key('dd'),
          value: 1,
          semanticLabel: 'Quality',
          items: const <DropdownMenuItem<int>>[
            DropdownMenuItem(value: 1, child: Text('High')),
          ],
          onChanged: onChanged,
        ),
      ),
    );
    await tester.pumpWidget(at(null));
    expect(opacityOf(tester, const Key('dd')), GlassControl.disabledOpacity);
    await tester.pumpWidget(at((_) {}));
    expect(opacityOf(tester, const Key('dd')), 1.0);
  });

  testWidgets(
    'a modal takes focus from its opener; Enter and Escape stay in it',
    (tester) async {
      var opened = 0;
      var dismissed = 0;
      var open = false;
      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (context, setState) => SizedBox(
              width: 400,
              height: 300,
              child: Stack(
                children: <Widget>[
                  Center(
                    child: GlassPill(
                      key: const Key('opener'),
                      label: 'Open',
                      onTap: () => setState(() {
                        opened++;
                        open = true;
                      }),
                    ),
                  ),
                  Positioned.fill(
                    child: GlassModalHost(
                      modal: open
                          ? GlassModalScrim(
                              key: const Key('dialog'),
                              onDismiss: () => setState(() {
                                dismissed++;
                                open = false;
                              }),
                              child: const Text('No focusable child'),
                            )
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(hasPrimaryFocusIn(const Key('opener')), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(
        hasPrimaryFocusIn(const Key('dialog')),
        isTrue,
        reason: 'the modal took focus from the opener',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened, 1, reason: 'Enter does not re-trigger the opener');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(dismissed, 1, reason: 'Escape reaches the dialog');
      expect(find.byKey(const Key('dialog')), findsNothing);
      expect(
        hasPrimaryFocusIn(const Key('opener')),
        isTrue,
        reason: 'focus goes back to the opener',
      );
    },
  );

  testWidgets(
    'an entering modal blocks the whole window; a leaving one is inert',
    (tester) async {
      var behind = 0;
      var inside = 0;
      var open = false;
      late StateSetter set;
      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (context, setState) {
              set = setState;
              return SizedBox(
                width: 400,
                height: 300,
                child: Stack(
                  children: <Widget>[
                    Positioned(
                      left: 0,
                      top: 0,
                      child: GlassPill(
                        key: const Key('behind'),
                        label: 'Behind',
                        onTap: () => behind++,
                      ),
                    ),
                    Positioned.fill(
                      child: GlassModalHost(
                        modal: open
                            ? GlassModalScrim(
                                dismissOnBarrierTap: false,
                                onDismiss: () {},
                                child: GlassPill(
                                  key: const Key('inside'),
                                  label: 'Inside',
                                  onTap: () => inside++,
                                ),
                              )
                            : null,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      set(() => open = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16)); // first frames
      expect(
        tester.getSize(find.byKey(const Key('modal_scrim'))),
        const Size(400, 300),
        reason: 'the barrier is full size while the dialog still scales',
      );
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('behind'))),
        // Hit-test warnings are expected: the barrier is on top.
      );
      await tester.pump();
      expect(behind, 0, reason: 'nothing behind the barrier is reachable');

      await tester.pumpAndSettle();
      final insideAt = tester.getCenter(find.byKey(const Key('inside')));
      set(() => open = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30)); // mid-exit
      expect(find.byKey(const Key('inside')), findsOneWidget);
      await tester.tapAt(insideAt);
      await tester.pump();
      expect(inside, 0, reason: 'a leaving modal ignores pointer input');
      await tester.pumpAndSettle();
    },
  );

  test(
    'a Display P3 accent keeps its colour space through the contrast fix',
    () {
      final accents = <Color>[
        DriveGlassPalette.defaultAccentP3,
        p3Color(0.10, 0.14, 0.40), // too dark on dark cards: must be lifted
        p3Color(0.55, 0.75, 1.0), // too light on light cards: must be deepened
      ];
      for (final accent in accents) {
        for (final b in Brightness.values) {
          DriveGlassTheme.build(
            brightness: b,
            accentColor: accent,
          ); // no assert
          final p = b == Brightness.dark
              ? DriveGlassPalette.dark(accent)
              : DriveGlassPalette.light(accent);
          expect(p.accentText.colorSpace, ColorSpace.displayP3);
          expect(
            wcagContrastRatio(
              p.accentText,
              b == Brightness.dark ? p.cardHoverSurface : p.cardInsetSurface,
            ),
            greaterThanOrEqualTo(4.6),
          );
        }
      }
    },
  );

  test('onFill picks near-black on light fills and white on dark ones', () {
    final p = DriveGlassPalette.dark(const Color(0xFF007AFF));
    expect(p.onFill(p.statusAmber), isNot(p.onAccent));
    expect(p.onFill(const Color(0xFF0A3D91)), p.onAccent);
  });

  group('semantics boundaries', () {
    testWidgets('every labelled pill is one node of its own, never merged '
        'into its container', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        host(
          Semantics(
            container: true,
            label: 'Toolbar',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const GlassPill(
                  key: Key('back'),
                  icon: Icons.chevron_left_rounded,
                  semanticLabel: 'Back',
                  tooltip: 'Back',
                ),
                GlassPill(
                  key: const Key('clear'),
                  chip: true,
                  label: 'Clear',
                  onTap: () {},
                ),
                const Text('Search library'),
              ],
            ),
          ),
        ),
      );
      // A disabled pill (dimmed) still owns the node its key finds.
      final back = tester.getSemantics(find.byKey(const Key('back')));
      expect(back.label, 'Back');
      expect(back.flagsCollection.isButton, isTrue);
      // A text pill is one button node carrying its own label, not a
      // nameless button plus a separate label node.
      final clear = tester.getSemantics(find.byKey(const Key('clear')));
      expect(clear.label, 'Clear');
      expect(clear.flagsCollection.isButton, isTrue);
      expect(clear.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      expect(clear.childrenCount, 0);
      final toolbar = tester.getSemantics(find.text('Search library'));
      expect(toolbar.label, isNot(contains('Back')));
      expect(toolbar.label, isNot(contains('Clear')));
      handle.dispose();
    });

    testWidgets('a progress strip reads its progress as a value, announces '
        'only its live message and keeps its trailing pill apart', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      Widget strip(double progress, String message) => host(
        GlassProgressStrip(
          key: const Key('strip'),
          visible: true,
          label: 'Syncing',
          detail: '${(progress * 10).round()} / 10',
          progress: progress,
          liveMessage: message,
          trailing: GlassPill(
            key: const Key('cancel'),
            icon: Icons.close_rounded,
            tooltip: 'Cancel',
            onTap: () {},
          ),
        ),
      );
      await tester.pumpWidget(strip(0.3, 'Sync started'));
      await tester.pumpAndSettle();
      final node = tester.getSemantics(
        find.byKey(const ValueKey<String>('progress_strip_visible')),
      );
      expect(node.label, 'Syncing');
      expect(node.value, '3 / 10, 30%');
      expect(node.flagsCollection.isLiveRegion, isFalse);
      expect(node.label, isNot(contains('Cancel')));
      expect(
        tester.getSemantics(find.byKey(const Key('cancel'))).label,
        'Cancel',
      );
      final live = find.bySemanticsLabel('Sync started');
      expect(live, findsOneWidget);
      expect(tester.getSemantics(live).flagsCollection.isLiveRegion, isTrue);

      // A tick changes the value only; the live message stays the same.
      await tester.pumpWidget(strip(0.6, 'Sync started'));
      await tester.pumpAndSettle();
      expect(node.value, '6 / 10, 60%');
      expect(find.bySemanticsLabel('Sync started'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a progress strip takes a corner radius', (tester) async {
      await tester.pumpWidget(
        host(
          const GlassProgressStrip(visible: true, label: 'Upload', radius: 7),
        ),
      );
      final box = tester.widget<Container>(
        find.byKey(const ValueKey<String>('progress_strip_visible')),
      );
      final shape =
          (box.decoration! as ShapeDecoration).shape
              as RoundedSuperellipseBorder;
      expect(shape.borderRadius, BorderRadius.circular(7));
    });
  });

  group('a hover cue survives a 1× display', () {
    Future<void> hover(WidgetTester tester, Finder target) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();
      await mouse.moveTo(tester.getCenter(target));
      await tester.pumpAndSettle();
    }

    double fieldBorder(WidgetTester tester) {
      final box = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(GlassFieldBox),
          matching: find.byType(AnimatedContainer),
        ),
      );
      return ((box.decoration! as BoxDecoration).border! as Border).top.width;
    }

    BorderSide checkboxBorder(WidgetTester tester) {
      final box = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(GlassCheckbox),
          matching: find.byType(AnimatedContainer),
        ),
      );
      final shape =
          (box.decoration! as ShapeDecoration).shape
              as RoundedSuperellipseBorder;
      return shape.side;
    }

    for (final dpr in <double>[1, 2]) {
      testWidgets('a field border thickens on hover at $dpr×', (tester) async {
        tester.view.devicePixelRatio = dpr;
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          host(
            const SizedBox(
              width: 240,
              child: GlassFieldBox(child: Text('Query')),
            ),
          ),
        );
        final rest = fieldBorder(tester);
        expect(rest, 1 / dpr); // one physical pixel
        await hover(tester, find.byType(GlassFieldBox));
        expect(fieldBorder(tester), closeTo(rest + 1 / dpr, 0.001));
      });

      testWidgets('a checked box lights up on hover at $dpr×', (tester) async {
        tester.view.devicePixelRatio = dpr;
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          host(GlassCheckbox(value: true, onChanged: (_) {})),
        );
        final rest = checkboxBorder(tester);
        expect(rest.width, 1 / dpr);
        await hover(tester, find.byType(GlassCheckbox));
        final lit = checkboxBorder(tester);
        expect(lit.width, closeTo(rest.width + 1 / dpr, 0.001));
        expect(lit.color, isNot(rest.color));
      });
    }
  });

  group('modal scrim pauses LiquidGlass pointer-light scheduling', () {
    testWidgets('tracks nested GlassModalScrim mounts symmetrically', (
      tester,
    ) async {
      expect(LiquidGlass.hasActiveModal, isFalse);

      Widget scrims(int count) => host(
        Stack(
          children: <Widget>[
            for (var i = 0; i < count; i++)
              GlassModalScrim(
                key: ValueKey<int>(i),
                onDismiss: () {},
                child: const SizedBox(width: 40, height: 40),
              ),
          ],
        ),
      );

      await tester.pumpWidget(scrims(1));
      expect(LiquidGlass.hasActiveModal, isTrue);

      await tester.pumpWidget(scrims(2));
      expect(LiquidGlass.hasActiveModal, isTrue);

      await tester.pumpWidget(scrims(1));
      expect(
        LiquidGlass.hasActiveModal,
        isTrue,
        reason: 'one modal scrim is still mounted',
      );

      await tester.pumpWidget(scrims(0));
      expect(LiquidGlass.hasActiveModal, isFalse);
    });

    testWidgets(
      'skips scheduling pointer-light frames while a GlassModalScrim is open',
      (tester) async {
        LiquidGlass.ready.value = false;
        addTearDown(() {
          LiquidGlass.ready.value = false;
          LiquidGlass.clearPointersForTest();
        });
        final loading = LiquidGlass.debugUse(LiquidGlass.asset);
        await tester.pump();
        await tester.runAsync(() => loading);
        expect(LiquidGlass.ready.value, isTrue);
        LiquidGlass.clearPointersForTest();

        Widget scene({required bool showModal}) => host(
          Stack(
            children: <Widget>[
              const Center(
                child: SizedBox(
                  width: 200,
                  height: 100,
                  child: LiquidGlassBackdrop(
                    radius: 12,
                    dark: true,
                    reduced: false,
                    style: LiquidGlassStyle(tint: 0.5),
                    child: SizedBox.expand(),
                  ),
                ),
              ),
              if (showModal)
                GlassModalScrim(
                  onDismiss: () {},
                  child: const SizedBox(width: 60, height: 60),
                ),
            ],
          ),
        );

        await tester.pumpWidget(scene(showModal: false));
        await tester.pump();
        final viewId = tester.view.viewId;
        final at = tester.getCenter(find.byType(LiquidGlassBackdrop));
        PointerEvent hover(Offset p) =>
            PointerHoverEvent(viewId: viewId, position: p);

        // Control: without a modal, hovering schedules a frame.
        LiquidGlass.handlePointerForTest(hover(at));
        expect(tester.binding.hasScheduledFrame, isTrue);
        await tester.pump();
        LiquidGlass.clearPointersForTest();

        // With a modal scrim mounted, settle its autofocus callback first, then
        // verify hovering schedules no pointer-light frame.
        await tester.pumpWidget(scene(showModal: true));
        await tester.pumpAndSettle();
        for (var dx = 0.0; dx < 20; dx += 5) {
          LiquidGlass.handlePointerForTest(hover(at + Offset(dx, 2)));
        }
        expect(tester.binding.hasScheduledFrame, isFalse);

        // Closing the modal resumes pointer-light frame scheduling.
        await tester.pumpWidget(scene(showModal: false));
        await tester.pump();
        LiquidGlass.handlePointerForTest(hover(at));
        expect(tester.binding.hasScheduledFrame, isTrue);
      },
    );
  });
}
