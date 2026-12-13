/// Intentions contain no cached Design identity or persistence authorization.
enum DesignToolbarIntent { newDesign, open, save, copyId }

/// A projection of the current shared state, never a command permission source.
class DesignToolbarViewState {
  const DesignToolbarViewState({
    required this.newEnabled,
    required this.openEnabled,
    required this.saveEnabled,
    required this.copyEnabled,
    required this.saveText,
    required this.saveTooltip,
    required this.activeText,
    required this.activeTooltip,
    this.creationUnavailableReason,
  });

  final bool newEnabled, openEnabled, saveEnabled, copyEnabled;
  final String saveText, saveTooltip, activeText, activeTooltip;
  final String? creationUnavailableReason;
}

/// The Workspace owns native widgets/signals; the editor owns commands/state.
abstract class DesignToolbarPort {
  /// Replaces the previous binding. Release affects only this binding, even if
  /// another editor has since acquired the same toolbar.
  void Function() bind(void Function(DesignToolbarIntent) onIntent);
  void render(DesignToolbarViewState state);
  void focusNew();
  void focusOpen();
}
