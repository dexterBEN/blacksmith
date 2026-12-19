import 'package:blacksmith_front/presentation/editor_3d/camera_zoom.dart';
import 'package:test/test.dart';

void main() {
  test('a fresh editor starts at the original fitted size', () {
    final zoom = CameraZoom();
    expect(zoom.factor, 1.0);
    expect(zoom.cameraSize(12), 12);
    expect(zoom.cameraSize(6.225), 6.225);
  });

  test('ordinary wheel steps multiply and divide the relative zoom', () {
    final zoomIn = CameraZoom(), zoomOut = CameraZoom();
    expect(zoomIn.applyWheel(zoomIn: true), isTrue);
    expect(zoomIn.factor, closeTo(1.1, 1e-12));
    expect(zoomIn.cameraSize(12), closeTo(12 / 1.1, 1e-12));
    expect(zoomOut.applyWheel(zoomIn: false), isTrue);
    expect(zoomOut.factor, closeTo(1 / 1.1, 1e-12));
    expect(zoomOut.cameraSize(12), closeTo(13.2, 1e-12));
  });

  test('opposite steps restore an intermediate factor away from bounds', () {
    final zoom = CameraZoom()..applyWheel(zoomIn: true);
    final intermediate = zoom.factor;
    for (var i = 0; i < 100; i++) {
      zoom.applyWheel(zoomIn: true);
      zoom.applyWheel(zoomIn: false);
    }
    expect(zoom.factor, closeTo(intermediate, 1e-12));
    zoom.applyWheel(zoomIn: false);
    expect(zoom.factor, closeTo(1.0, 1e-12));
  });

  test('both limits clamp and repeated input cannot move beyond them', () {
    final zoom = CameraZoom();
    for (var i = 0; i < 100; i++) {
      zoom.applyWheel(zoomIn: true);
    }
    expect(zoom.factor, 2.0);
    expect(zoom.cameraSize(12), 6);
    expect(zoom.applyWheel(zoomIn: true), isFalse);
    expect(zoom.applyWheel(zoomIn: false), isTrue);
    for (var i = 0; i < 100; i++) {
      zoom.applyWheel(zoomIn: false);
    }
    expect(zoom.factor, 0.5);
    expect(zoom.cameraSize(12), 24);
    expect(zoom.applyWheel(zoomIn: false), isFalse);
    expect(zoom.applyWheel(zoomIn: true), isTrue);
  });

  test('recomputed baselines preserve zoom without cumulative scaling', () {
    final zoom = CameraZoom()..applyWheel(zoomIn: true, wheelFactor: 2);
    final factor = zoom.factor;
    for (final baseline in [12.0, 8.0, 18.0, 12.0]) {
      expect(zoom.cameraSize(baseline), closeTo(baseline / factor, 1e-12));
      expect(zoom.factor, factor);
    }
  });

  test('fractional wheel amounts are reversible and zero falls back to one',
      () {
    final zoom = CameraZoom();
    zoom.applyWheel(zoomIn: true, wheelFactor: 0.5);
    expect(zoom.factor * zoom.factor, closeTo(1.1, 1e-12));
    zoom.applyWheel(zoomIn: false, wheelFactor: 0.5);
    expect(zoom.factor, closeTo(1, 1e-12));
    zoom.applyWheel(zoomIn: true, wheelFactor: 0);
    expect(zoom.factor, closeTo(1.1, 1e-12));
    zoom.applyWheel(zoomIn: false, wheelFactor: 0);
    expect(zoom.factor, closeTo(1, 1e-12));
  });

  test('malformed wheel amounts preserve the current factor', () {
    final zoom = CameraZoom()..applyWheel(zoomIn: true);
    final previous = zoom.factor;
    for (final amount in [
      -1.0,
      double.nan,
      double.infinity,
      -double.infinity
    ]) {
      for (final direction in [true, false]) {
        expect(
            zoom.applyWheel(zoomIn: direction, wheelFactor: amount), isFalse);
        expect(zoom.factor, previous);
      }
    }
  });

  test('very large finite wheel amounts still reach finite bounds', () {
    final zoom = CameraZoom();
    zoom.applyWheel(zoomIn: true, wheelFactor: double.maxFinite);
    expect(zoom.factor, 2.0);
    zoom.applyWheel(zoomIn: false, wheelFactor: double.maxFinite);
    expect(zoom.factor, 0.5);
  });

  test('invalid or overflowing camera sizes are rejected without changing zoom',
      () {
    final zoom = CameraZoom()..applyWheel(zoomIn: false);
    final previous = zoom.factor;
    for (final size in [
      0.0,
      -1.0,
      double.nan,
      double.infinity,
      -double.infinity
    ]) {
      expect(zoom.cameraSize(size), isNull);
    }
    expect(zoom.factor, previous);
    zoom.applyWheel(zoomIn: false, wheelFactor: 100);
    expect(zoom.cameraSize(double.maxFinite), isNull);
    zoom.applyWheel(zoomIn: true, wheelFactor: 100);
    expect(zoom.cameraSize(double.minPositive), isNull);
  });

  test('zoom state belongs to one editor instance', () {
    final first = CameraZoom()..applyWheel(zoomIn: true);
    final second = CameraZoom();
    expect(first.factor, closeTo(1.1, 1e-12));
    expect(second.factor, 1.0);
  });
}
