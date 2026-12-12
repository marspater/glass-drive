import 'package:flutter/foundation.dart';

/// Where the native window sits on its screen.
///
/// macOS' own green-button menu (Fill, Move & Resize, Enter Full Screen) belongs
/// to AppKit; these are the matching arrangements the app drives itself so the
/// Window menu offers the same set.
enum WindowArrangement {
  fill('fill'),
  tileLeft('tileLeft'),
  tileRight('tileRight');

  const WindowArrangement(this.bridgeName);

  /// The name the host bridge sends and receives.
  final String bridgeName;

  static WindowArrangement? fromBridgeName(Object? name) => switch (name) {
    'fill' => WindowArrangement.fill,
    'tileLeft' => WindowArrangement.tileLeft,
    'tileRight' => WindowArrangement.tileRight,
    _ => null,
  };
}

/// What the native window is doing, as the Window menu has to describe it.
@immutable
class WindowChromeState {
  const WindowChromeState({
    this.arrangement,
    this.isZoomed = false,
    this.isFullScreen = false,
  });

  /// Before the host bridge has reported anything.
  static const WindowChromeState unknown = WindowChromeState();

  final WindowArrangement? arrangement;

  /// Zoomed to the visible frame, away from the size the user gave the window.
  final bool isZoomed;
  final bool isFullScreen;

  /// The window already covers the screen without being in full screen.
  bool get isFilled => arrangement == WindowArrangement.fill || isZoomed;

  /// Reads the host bridge's report. A payload that is not a map at all leaves
  /// the unknown state; a key the host left out is simply false.
  factory WindowChromeState.fromMap(Object? map) => switch (map) {
    final Map<Object?, Object?> values => WindowChromeState(
      arrangement: WindowArrangement.fromBridgeName(values['arrangement']),
      isZoomed: values['isZoomed'] == true,
      isFullScreen: values['isFullScreen'] == true,
    ),
    _ => WindowChromeState.unknown,
  };

  @override
  bool operator ==(Object other) =>
      other is WindowChromeState &&
      other.arrangement == arrangement &&
      other.isZoomed == isZoomed &&
      other.isFullScreen == isFullScreen;

  @override
  int get hashCode => Object.hash(arrangement, isZoomed, isFullScreen);

  @override
  String toString() =>
      'WindowChromeState(arrangement: $arrangement, isZoomed: $isZoomed, '
      'isFullScreen: $isFullScreen)';
}
