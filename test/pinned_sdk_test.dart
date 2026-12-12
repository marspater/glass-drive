import 'package:flutter_test/flutter_test.dart';

import 'pinned_sdk.dart';

void main() {
  test(
    'this run uses the pinned Flutter SDK',
    requireFrameworkWithAccessibilityFix,
  );
}
