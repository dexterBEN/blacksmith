import 'dart:async' as async;
import 'dart:math' as math;
import 'package:godot_dart/godot_dart.dart';
import '../../domain/bloc/design/design_cubit.dart';
import 'workspace_3d.dart';
import 'design_browser_3d.dart';
import 'resource_configuration_editor_3d.dart';

/// Presentation only: native controls and the scene-owned state subscription.
/// The shared Cubit, request, active Design and discard policy outlive scenes.
class DesignEditor3D {
  DesignEditor3D(Node owner, this._cubit, this._onModalChanged) {
    _controls = owner.getNodeT<Control>('DesignLayer/DesignControls')!;
    _new =
        owner.getNodeT<Button>('${Workspace3D.header}/Rows/Actions/NewDesign')!;
    _open = owner
        .getNodeT<Button>('${Workspace3D.header}/Rows/Actions/OpenDesign')!;
    _save = owner
        .getNodeT<Button>('${Workspace3D.header}/Rows/Actions/SaveDesign')!;
    _copy = owner
        .getNodeT<Button>('${Workspace3D.header}/Rows/Actions/CopyDesignId')!;
    _open.pressed.connect(owner, () {
      if (_cubit != null) async.unawaited(_cubit.browseDesigns());
    });
    _save.pressed.connect(owner, () {
      if (_cubit != null) async.unawaited(_cubit.save());
    });
    _copy.pressed.connect(owner, () {
      final id = _cubit?.state.active?.id;
      if (id != null) DisplayServer.singleton.clipboardSet(id);
    });
    _active = owner.getNodeT<Label>(Workspace3D.status)!;
    _shade = _controls.getNodeT<ColorRect>('Shade')!;
    _dialog = _shade.getNodeT<Panel>('Dialog')!;
    _name = _dialog.getNodeT<LineEdit>('Name')!;
    _discard = _dialog.getNodeT<CheckButton>('Discard')!;
    _feedback = _dialog.getNodeT<Label>('Feedback')!;
    _create = _dialog.getNodeT<Button>('Create')!;
    _cancel = _dialog.getNodeT<Button>('Cancel')!;
    _new.pressed.connect(owner, () => _cubit?.open());
    _cancel.pressed.connect(owner, () => _cubit?.cancel());
    _create.pressed.connect(owner, () {
      final cubit = _cubit;
      if (cubit != null) async.unawaited(cubit.submit());
    });
    _name.textChanged.connect(owner, (name) => _cubit?.changeName(name));
    _name.textSubmitted.connect(owner, (_) {
      final cubit = _cubit;
      if (cubit != null && cubit.state.canSubmit) {
        async.unawaited(cubit.submit());
      }
    });
    _discard.toggled
        .connect(owner, (approved) => _cubit?.approveDiscard(approved));
    final packed = ResourceLoader.singleton.load(
      'res://scenes/isometric_3d/resource_configuration_controls.tscn',
    )! as PackedScene;
    owner.getNodeT<Node>('DesignLayer')!.addChild(packed.instantiate()!);
    _configuration = owner.getNodeT<ResourceConfigurationEditor3D>(
      'DesignLayer/ConfigurationControls',
    )!;
    _configuration.configure(
      onTextChanged: (text) => _dispatchConfiguration((cubit) {
        if (!cubit.state.configurationDraft!.uncertain) {
          cubit.changeResourceConfigurationText(text);
        }
      }),
      onConsentChanged: (approved) => _dispatchConfiguration((cubit) {
        final draft = cubit.state.configurationDraft!;
        if (!draft.uncertain &&
            cubit.deploymentEnabled &&
            cubit.validDeploymentTarget) {
          cubit.approveDeployment(approved);
        }
      }),
      onSaveRequested: () => _dispatchConfiguration((cubit) {
        async.unawaited(cubit.saveResourceConfiguration());
      }),
      onDeployRequested: () => _dispatchConfiguration((cubit) {
        if (cubit.checksDeployment ||
            cubit.deploymentEnabled &&
                cubit.state.configurationDraft!.consent) {
          async.unawaited(cubit.deployResourceConfiguration());
        }
      }),
      onCancelRequested: () => _dispatchConfiguration((cubit) {
        cubit.cancelResourceConfiguration();
      }),
    );
    _configuration.resize(owner.getViewport()!.getVisibleRect().size);
    _browser = owner.getNodeT<DesignBrowser3D>(DesignBrowser3D.root)!;
    _browser.configure(
      onSearchChanged: (query) => _browserCubit?.searchDesigns(query),
      onDesignSelected: (id) {
        final cubit = _browserCubit;
        cubit?.selectDesign(id);
        return cubit?.state.openId ?? '';
      },
      onPageStep: (step) {
        final cubit = _browserCubit;
        if (cubit != null) {
          cubit.changeDesignPage(cubit.state.browser.page + step);
        }
      },
      onDiscardApprovalChanged: (approved) =>
          _browserCubit?.approveDiscard(approved),
      onSubmitRequested: () {
        final cubit = _browserCubit;
        if (cubit != null && cubit.state.canSubmit) {
          async.unawaited(cubit.submit());
        }
      },
      onCancelRequested: () {
        final cubit = _browserCubit;
        if (cubit != null && !cubit.state.pending) cubit.cancel();
      },
      onRetryRequested: () {
        final cubit = _browserCubit;
        if (cubit != null && !cubit.state.pending) {
          async.unawaited(cubit.refreshDesigns());
        }
      },
      onNewDesignRequested: () {
        final cubit = _browserCubit;
        if (cubit != null && !cubit.state.pending) cubit.open();
      },
      onRestoreOpenFocus: () {
        final cubit = _cubit;
        if (!_disposed &&
            cubit != null &&
            !cubit.isClosed &&
            !cubit.state.modalOpen &&
            !cubit.state.pending) {
          _open.grabFocus();
        }
      },
    );
    _subscription = _cubit?.stream.listen(_render);
    _render(_cubit?.state ?? const DesignState());
    if (_cubit == null) {
      _new.setTooltipText(
          'Design creation is unavailable in this isolated preview.');
    }
  }

  final DesignCubit? _cubit;
  final void Function(bool) _onModalChanged;
  async.StreamSubscription<DesignState>? _subscription;
  late final Control _controls;
  late final Panel _dialog;
  late final ColorRect _shade;
  late final Button _new, _create, _cancel, _open, _save, _copy;
  late final Label _active, _feedback;
  late final LineEdit _name;
  late final CheckButton _discard;
  late final ResourceConfigurationEditor3D _configuration;
  late final DesignBrowser3D _browser;
  bool _wasOpen = false;
  bool _disposed = false;
  DesignState? _configurationProjection;
  ConfigurationCapabilities _configurationCapabilities =
      const ConfigurationCapabilities();
  bool get isOpen =>
      (_cubit?.state.modalOpen ?? false) || (_cubit?.state.pending ?? false);
  bool handleInput(InputEvent? event) => _browser.isOpen
      ? _browser.handleInput(event)
      : _configuration.handleInput(event);

  // Native signals can arrive before an asynchronous stream projection. Every
  // command therefore resolves the current shared state at dispatch time.
  DesignCubit? get _browserCubit {
    final cubit = _cubit;
    if (_disposed ||
        cubit == null ||
        cubit.isClosed ||
        !cubit.state.dialogOpen ||
        cubit.state.mode != DesignDialogMode.open) {
      return null;
    }
    return cubit;
  }

  ConfigurationCapabilities _capabilitiesFor(DesignCubit? cubit) {
    if (cubit == null ||
        cubit.isClosed ||
        cubit.state.configurationDraft == null) {
      return const ConfigurationCapabilities();
    }
    return ConfigurationCapabilities(
      checksDeployment: cubit.checksDeployment,
      retriesDeployment: cubit.retriesDeployment,
      deploymentEnabled: cubit.deploymentEnabled,
      validDeploymentTarget: cubit.validDeploymentTarget,
      deploymentReview: cubit.deploymentReview,
    );
  }

  void _renderConfiguration() {
    if (_disposed) return;
    final cubit = _cubit;
    // Getters read Cubit.state. Capture both synchronously from the live Cubit,
    // never mix a queued stream snapshot with capabilities for a newer draft.
    final state =
        cubit == null || cubit.isClosed ? const DesignState() : cubit.state;
    final capabilities = _capabilitiesFor(cubit);
    _configurationProjection = state;
    _configurationCapabilities = capabilities;
    _configuration.render(state, capabilities);
  }

  void _dispatchConfiguration(void Function(DesignCubit) action) {
    final cubit = _cubit;
    if (_disposed || cubit == null || cubit.isClosed) return;
    final draft = cubit.state.configurationDraft;
    if (draft == null ||
        cubit.state.pending ||
        !identical(draft, _configurationProjection?.configurationDraft) ||
        _capabilitiesFor(cubit).signature !=
            _configurationCapabilities.signature) {
      // An old button must not become a write, deployment or recovery command
      // for another draft/mode. Show the current state and require a fresh intent.
      _renderConfiguration();
      return;
    }
    action(cubit);
    // Native edits can arrive before stream delivery. Immediate projection keeps
    // rapid text/consent events current and closes the duplicate-command window.
    _renderConfiguration();
  }

  void _render(DesignState state) {
    if (_disposed) return;
    final blocked = state.modalOpen || state.pending;
    final opening = state.mode == DesignDialogMode.open;
    _new.setDisabled(_cubit == null || blocked);
    _open.setDisabled(!(_cubit?.supportsPersistence ?? false) || blocked);
    _save
      ..setDisabled(state.active == null || !state.canSave || blocked)
      ..setText(state.saveUncertain ? 'Check Save' : 'Save')
      ..setTooltipText(state.persistenceMessage);
    _copy.setDisabled(
        state.active == null || state.active!.id.isEmpty || blocked);
    _active.setText(state.active == null
        ? state.pending
            ? (state.status == DesignStatus.loading
                ? 'Opening Design…'
                : 'Creating Design…')
            : 'No active Design · Create or open a Design'
        : '${state.active!.name} · ${state.persistenceMessage}');
    _active.setTooltipText(state.active == null
        ? _active.getText()
        : '${_active.getText()}\nDesign ID: ${state.active!.id}');
    final creating = state.dialogOpen && !opening;
    _shade.setVisible(creating);
    _browser.render(state);
    _renderConfiguration();
    _onModalChanged(blocked);
    if (_name.getText() != state.name) _name.setText(state.name);
    _name.setEditable(!state.pending);
    _discard
      ..setText(opening
          ? 'Replace unsaved placements after a successful load'
          : 'Clear unsaved placements after creation')
      ..setVisible(state.requiresDiscard)
      ..setDisabled(state.pending)
      ..setPressedNoSignal(state.discardApproved);
    _create
      ..setDisabled(!state.canSubmit)
      ..setText(state.pending
          ? (opening ? 'Opening…' : 'Creating…')
          : (opening ? 'Open' : 'Create'));
    _cancel.setDisabled(state.pending);
    _feedback.setText(state.pending
        ? (opening
            ? 'Opening Design… Local placements are preserved until loading succeeds.'
            : 'Creating Design… Please wait. Closing this dialog cannot cancel a request already sent.')
        : state.error ??
            (state.requiresDiscard
                ? (opening
                    ? 'Unsaved local placements will be replaced only after a successful load.'
                    : 'Current placements are unsaved. Confirm clearing them only after the API creates the new Design.')
                : (opening
                    ? 'Loads all supported Cloud Storage placements and existing configurations. No GCP operations.'
                    : 'The new Design starts empty. Save Cloud Storage placements explicitly; no bucket settings are invented.')));
    if (creating && !_wasOpen) _name.grabFocus();
    if (!state.modalOpen && _wasOpen) _new.grabFocus();
    _wasOpen = creating;
  }

  void resize(Vector2 viewport) {
    _configuration.resize(viewport);
    _browser.resize();
    final width = math.min(520.0, viewport.x - 32);
    const height = 300.0;
    _dialog
      ..setPosition(
          Vector2(x: (viewport.x - width) / 2, y: (viewport.y - height) / 2))
      ..setSize(Vector2(x: width, y: height));
    void place(Control control, double x, double y, double w, double h) {
      control
        ..setPosition(Vector2(x: x, y: y))
        ..setSize(Vector2(x: w, y: h));
    }

    place(_dialog.getNodeT<Label>('Title')!, 16, 12, width - 32, 30);
    place(_dialog.getNodeT<Label>('NameLabel')!, 16, 50, width - 32, 24);
    place(_name, 16, 78, width - 32, 36);
    place(_discard, 12, 120, width - 24, 32);
    place(_feedback, 16, 158, width - 32, 80);
    place(_cancel, width - 232, 250, 100, 36);
    place(_create, width - 120, 250, 104, 36);
  }

  void dispose() {
    _disposed = true;
    _configuration.detach();
    _configurationProjection = null;
    _configurationCapabilities = const ConfigurationCapabilities();
    _browser.detach();
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) async.unawaited(subscription.cancel());
  }
}
