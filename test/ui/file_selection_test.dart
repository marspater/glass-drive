import 'package:drive_glass/ui/state/file_selection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late FileSelection s;
  setUp(() => s = FileSelection()..order = <String>['a', 'b', 'c', 'd', 'e']);

  test('click, toggle, extendTo', () {
    s.click('b');
    expect(s.ids, {'b'});
    s.toggle('d');
    expect(s.ids, {'b', 'd'});
    s.toggle('b');
    expect(s.ids, {'d'});
    expect(s.anchor, 'b');
    s.click('b');
    s.extendTo('d');
    expect(s.ids, {'b', 'c', 'd'});
    s.extendTo('a');
    expect(s.ids, {'a', 'b'});
    s.click('e');
    s.extendTo('d', additive: true);
    s.extendTo('c', additive: true);
    expect(s.ids, {'c', 'd', 'e'});
  });

  test('selectAll, clear and notifications', () {
    var n = 0;
    s.addListener(() => n++);
    s.selectAll();
    expect(s.ids.length, 5);
    s.clear();
    expect(s.isEmpty, isTrue);
    s.clear();
    expect(n, 2);
  });

  test('rubberBand replaces, or adds to the selection at the start', () {
    s.click('a');
    s.rubberBand(['b', 'c']);
    expect(s.ids, {'b', 'c'});
    s.endRubberBand();
    s.click('a');
    s.rubberBand(['b'], additive: true);
    s.rubberBand(['c'], additive: true);
    expect(s.ids, {'a', 'c'});
    s.endRubberBand();
  });

  test('an empty rubber band also drops the anchor and focus', () {
    s.click('a');
    s.rubberBand(<String>[]);
    s.endRubberBand();
    expect(s.ids, isEmpty);
    expect(s.anchor, isNull);
    expect(s.focus, isNull);
  });

  test('move clamps and extends', () {
    s.move(1);
    expect(s.ids, {'a'});
    s.move(-1);
    expect(s.ids, {'a'});
    s.move(3);
    expect(s.ids, {'d'});
    s.move(-2, extend: true);
    expect(s.ids, {'b', 'c', 'd'});
    expect(s.focus, 'b');
    s.move(10);
    expect(s.ids, {'e'});
  });

  test('retain drops hidden ids and focus', () {
    s.click('b');
    s.toggle('c');
    s.retain(['a', 'b']);
    expect(s.ids, {'b'});
    expect(s.focus, isNull);
    expect(s.anchor, isNull);
  });
}
