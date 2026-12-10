import 'dart:ffi';
import 'dart:math' as math;
import 'package:godot_dart/godot_dart.dart';
import '../../domain/bloc/design/design_cubit.dart' show DesignState;

part 'resource_configuration_editor_3d.g.dart';

/// Values derived by the coordinator from the same live state being projected.
/// The component never derives deployment policy or accesses a Cubit instance.
class ConfigurationCapabilities {
  const ConfigurationCapabilities({
    this.checksDeployment = false,
    this.retriesDeployment = false,
    this.deploymentEnabled = false,
    this.validDeploymentTarget = false,
    this.deploymentReview = '',
  });
  final bool checksDeployment,
      retriesDeployment,
      deploymentEnabled,
      validDeploymentTarget;
  final String deploymentReview;
  Object get signature => (
        checksDeployment,
        retriesDeployment,
        deploymentEnabled,
        validDeploymentTarget,
        deploymentReview,
      );
}

/// Scene-local native presentation. Commands and shared state belong to the owner.
@GodotScript()
class ResourceConfigurationEditor3D extends Control {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<ResourceConfigurationEditor3D> get sTypeInfo =>
      _$ResourceConfigurationEditor3DTypeInfo();
  @override
  ExtensionTypeInfo<ResourceConfigurationEditor3D> get typeInfo => sTypeInfo;
  @pragma('vm:entry-point')
  ResourceConfigurationEditor3D() : super();
  @pragma('vm:entry-point')
  ResourceConfigurationEditor3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  late final ColorRect _shade;
  late final Panel _dialog;
  late final TextEdit _json;
  late final Label _feedback;
  late final Button _save, _cancel, _close, _deploy;
  late final CheckButton _consent;
  final _disconnect = <void Function()>[];
  bool _active = false, _initialized = false, _configured = false;
  bool _projecting = false, _wasOpen = false;
  DesignState? _state;
  void Function(String)? _onTextChanged;
  void Function(bool)? _onConsentChanged;
  void Function()? _onSaveRequested, _onDeployRequested, _onCancelRequested;

  bool get isOpen =>
      _active &&
      _initialized &&
      _configured &&
      _state?.configurationDraft != null &&
      _shade.isVisibleInTree();
  bool get _canDeliver => isOpen && !_projecting && !_state!.pending;

  void configure({
    required void Function(String) onTextChanged,
    required void Function(bool) onConsentChanged,
    required void Function() onSaveRequested,
    required void Function() onDeployRequested,
    required void Function() onCancelRequested,
  }) {
    if (!_active || !_initialized) return;
    _onTextChanged = onTextChanged;
    _onConsentChanged = onConsentChanged;
    _onSaveRequested = onSaveRequested;
    _onDeployRequested = onDeployRequested;
    _onCancelRequested = onCancelRequested;
    _configured = true;
    _bindSignals();
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    if (_initialized) {
      _shade.setVisible(false);
      _bindSignals();
    }
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    _shade = getNodeT<ColorRect>('Shade')!;
    _dialog = getNodeT<Panel>('Shade/Dialog')!;
    _json = _dialog.getNodeT<TextEdit>('Json')!;
    _save = _dialog.getNodeT<Button>('Save')!;
    _cancel = _dialog.getNodeT<Button>('Cancel')!;
    _close = _dialog.getNodeT<Button>('Close')!;
    _deploy = _dialog.getNodeT<Button>('Deploy')!;
    _consent = _dialog.getNodeT<CheckButton>('Consent')!;
    _feedback = _dialog.getNodeT<Label>('FeedbackScroll/Feedback')!;
    _initialized = true;
    _shade.setVisible(false);
    _bindSignals();
  }

  void _connectButton(Button button, void Function() action) {
    final key = button.pressed.connect(this, () {
      if (_canDeliver && button.isVisibleInTree() && !button.isDisabled()) {
        action();
      }
    });
    _disconnect.add(() => button.pressed.disconnect(key));
  }

  void _bindSignals() {
    if (!_active || !_initialized || _disconnect.isNotEmpty) return;
    _connectButton(_save, () => _onSaveRequested?.call());
    _connectButton(_deploy, () => _onDeployRequested?.call());
    _connectButton(_cancel, () => _onCancelRequested?.call());
    _connectButton(_close, () => _onCancelRequested?.call());
    final textKey = _json.textChanged.connect(this, () {
      if (_canDeliver && _json.isEditable()) {
        _onTextChanged?.call(_json.getText());
      }
    });
    _disconnect.add(() => _json.textChanged.disconnect(textKey));
    final consentKey = _consent.toggled.connect(this, (bool value) {
      if (_canDeliver && _consent.isVisibleInTree() && !_consent.isDisabled()) {
        _onConsentChanged?.call(value);
      }
    });
    _disconnect.add(() => _consent.toggled.disconnect(consentKey));
  }

  void detach() {
    _configured = false;
    _onTextChanged = null;
    _onConsentChanged = null;
    _onSaveRequested = null;
    _onDeployRequested = null;
    _onCancelRequested = null;
    _state = null;
    _wasOpen = false;
    for (final disconnect in _disconnect) {
      disconnect();
    }
    _disconnect.clear();
    if (_active && _initialized) _shade.setVisible(false);
  }

  @override
  void vExitTree() {
    detach();
    _active = false;
  }

  void render(
    DesignState state, [
    ConfigurationCapabilities capabilities = const ConfigurationCapabilities(),
  ]) {
    if (!_active || !_initialized || !_configured) return;
    _state = state;
    _projecting = true;
    try {
      final draft = state.configurationDraft;
      _shade.setVisible(draft != null);
      if (draft == null) {
        _wasOpen = false;
        return;
      }
      if (_json.getText() != draft.text) _json.setText(draft.text);
      _consent.setPressedNoSignal(draft.consent);
      final outcome = draft.resource.deployment;
      final checking = capabilities.checksDeployment;
      _deploy
        ..setText(
          checking
              ? 'Check deployment'
              : (capabilities.retriesDeployment)
                  ? 'Retry deployment'
                  : 'Save & Deploy',
        )
        ..setDisabled(
          state.pending ||
              (!checking &&
                  (!draft.consent || !(capabilities.deploymentEnabled))),
        );
      _consent.setDisabled(
        state.pending ||
            draft.uncertain ||
            !(capabilities.deploymentEnabled) ||
            !(capabilities.validDeploymentTarget),
      );
      _dialog.getNodeT<Label>('Review')!.setText(capabilities.deploymentReview);
      _json.setEditable(!state.pending && !draft.uncertain);
      _save
        ..setDisabled(state.pending)
        ..setText(
          state.pending
              ? 'Please wait…'
              : draft.uncertain
                  ? 'Check Save'
                  : 'Save configuration',
        );
      _cancel.setDisabled(state.pending);
      _close.setDisabled(state.pending);
      _dialog.getNodeT<Label>('Target')!.setText(
            'Design: ${draft.designId}\nTile: (${draft.position.row}, ${draft.position.col}) · '
            '${draft.resource.id == null ? "New resource" : "Resource revision ${draft.resource.revision}"}',
          );
      final legacy =
          draft.original != null && draft.original!.configuration == null;
      _dialog.getNodeT<Label>('Notice')!.setText(
            legacy
                ? 'Unconfigured resource. Enter projectId, bucketName and location. Save configuration does not deploy. Never paste credentials.'
                : draft.original == null
                    ? 'Example identifiers: replace projectId and bucketName. Save configuration does not deploy. Never paste credentials.'
                    : 'Edit this saved configuration. Save configuration does not deploy. Never paste credentials.',
          );
      _feedback.setText(
        state.pending
            ? (draft.uncertain
                ? 'Checking the original Resource ID (read only)…'
                : draft.deploymentCommand
                    ? 'Saving and checking deployment…'
                    : 'Saving configuration… The grid changes only after confirmation.')
            : '${draft.error ?? (outcome?.describe(draft.resource.revision) ?? "Ready. Save configuration does not deploy.")}'
                '${draft.uncertain ? "\nOutcome unknown. Check deployment verifies the original intent; it never creates a bucket. Closing keeps the recovery guard." : ""}',
      );
      if (!_wasOpen) _json.grabFocus();
      _wasOpen = true;
    } finally {
      _projecting = false;
    }
  }

  bool handleInput(InputEvent? event) {
    if (!isOpen ||
        _projecting ||
        event is! InputEventKey ||
        !event.isPressed() ||
        event.getKeycode() != Key.escape) {
      return false;
    }
    if (_canDeliver) {
      _onCancelRequested?.call();
    }
    return true;
  }

  void resize(Vector2 viewport) {
    if (!_active || !_initialized || !_configured) return;
    final width = math.min(760.0, viewport.x - 32);
    final height = math.min(640.0, viewport.y - 32);
    _dialog
      ..setPosition(
        Vector2(x: (viewport.x - width) / 2, y: (viewport.y - height) / 2),
      )
      ..setSize(Vector2(x: width, y: height));
    void place(String name, double x, double y, double w, double h) {
      _dialog.getNodeT<Control>(name)!
        ..setPosition(Vector2(x: x, y: y))
        ..setSize(Vector2(x: w, y: h));
    }

    place('Title', 16, 12, width - 80, 32);
    place('Close', width - 52, 12, 36, 32);
    place('Target', 16, 52, width - 32, 44);
    place('Notice', 16, 104, width - 32, 48);
    place('Json', 16, 160, width - 32, height - 416);
    place('Review', 16, height - 244, width - 32, 56);
    place('Consent', 16, height - 180, width - 32, 40);
    place('FeedbackScroll', 16, height - 132, width - 32, 68);
    _feedback.setCustomMinimumSize(Vector2(x: width - 64, y: 0));
    place('Cancel', width - 492, height - 52, 100, 36);
    place('Save', width - 380, height - 52, 176, 36);
    place('Deploy', width - 192, height - 52, 176, 36);
  }
}
