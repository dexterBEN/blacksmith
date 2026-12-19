import 'dart:math' as math;

/// Editor-local orthographic zoom, independent of the fitted viewport size.
class CameraZoom {
  static const minimumFactor = 0.5;
  static const maximumFactor = 2.0;
  static const step = 1.1;

  double _factor = 1.0;
  double get factor => _factor;

  /// Returns whether the factor changed. Godot can report zero when precise
  /// wheel amounts are unsupported; treat that as one ordinary wheel step.
  bool applyWheel({required bool zoomIn, double wheelFactor = 1.0}) {
    if (!wheelFactor.isFinite || wheelFactor < 0) return false;
    final amount = wheelFactor == 0 ? 1.0 : wheelFactor;
    final multiplier = math.pow(step, amount).toDouble();
    final next = (zoomIn ? _factor * multiplier : _factor / multiplier)
        .clamp(minimumFactor, maximumFactor)
        .toDouble();
    if (next == _factor) return false;
    _factor = next;
    return true;
  }

  /// Reject invalid/overflowing sizes so native camera state is left untouched.
  double? cameraSize(double fittedSize) {
    if (!fittedSize.isFinite || fittedSize <= 0) return null;
    final size = fittedSize / _factor;
    return size.isFinite && size > 0 ? size : null;
  }
}
