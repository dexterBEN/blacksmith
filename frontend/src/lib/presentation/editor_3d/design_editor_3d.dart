import 'dart:async' as async;
import 'dart:ffi';
import 'dart:math' as math;
import 'package:godot_dart/godot_dart.dart';
import '../../domain/bloc/design/design_cubit.dart';
import 'design_toolbar.dart';
import 'design_browser_3d.dart';
import 'resource_configuration_editor_3d.dart';

part 'design_editor_3d.g.dart';

/// Scene-owned feature coordinator. Shared state and requests outlive this view.
/// The composition root supplies the toolbar and the root-owned sibling view.
@GodotScript()
class DesignEditor3D extends Control {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<DesignEditor3D> get sTypeInfo =>
      _$DesignEditor3DTypeInfo();
  @override
  ExtensionTypeInfo<DesignEditor3D> get typeInfo => sTypeInfo;
  @pragma('vm:entry-point')
  DesignEditor3D() : super();
  @pragma('vm:entry-point')
  DesignEditor3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  DesignCubit? _cubit;
  DesignToolbarPort? _toolbar;
  ResourceConfigurationEditor3D? _configuration;
  void Function(bool)? _onModalChanged;
  async.StreamSubscription<DesignState>? _subscription;
  void Function()? _releaseToolbar, _releaseReady;
  final _disconnect = <void Function()>[];
  late final Panel _dialog;
  late final ColorRect _shade;
  late final Button _create, _cancel;
  late final Label _feedback;
  late final LineEdit _name;
  late final CheckButton _discard;
  late final DesignBrowser3D _browser;
  bool _active = false,
      _initialized = false,
      _configured = false,
      _bound = false;
  bool _projecting = false, _wasOpen = false;
  int _generation = 0;
  DesignState? _configurationProjection;
  ConfigurationCapabilities _configurationCapabilities =
      const ConfigurationCapabilities();

  bool get _canRender => _active && _initialized && _configured && _bound;
  bool _current(int generation) =>
      _active && _configured && generation == _generation;
  DesignCubit? get _currentCubit {
    final cubit = _cubit;
    return _canRender && cubit != null && !cubit.isClosed ? cubit : null;
  }

  DesignCubit? get _commandCubit => _projecting ? null : _currentCubit;
  bool get isOpen {
    final state = _currentCubit?.state;
    return state != null && (state.modalOpen || state.pending);
  }

  /// Call after sibling entry/readiness. Pre-ready configuration is staged;
  /// reinsertion never resurrects the old owner and needs explicit configuration.
  void configure({
    DesignCubit? cubit,
    DesignToolbarPort? toolbar,
    ResourceConfigurationEditor3D? configuration,
    required void Function(bool) onModalChanged,
  }) {
    detach();
    _cubit = cubit;
    _toolbar = toolbar;
    _configuration = configuration;
    _onModalChanged = onModalChanged;
    _configured = true;
    _activate();
  }

  /// Workspace can replace its native adapter without resetting this editor's
  /// subscription, modal/configuration callbacks or already-dispatched work.
  void setToolbar(DesignToolbarPort? toolbar) {
    if (identical(_toolbar, toolbar)) return;
    _releaseToolbar?.call();
    _releaseToolbar = null;
    _toolbar = toolbar;
    if (_canRender) {
      _bindToolbar();
      if (toolbar != null) _renderCurrent();
    }
  }

  void _bindToolbar() {
    final generation = _generation;
    _releaseToolbar = _toolbar?.bind((intent) {
      if (_current(generation)) _toolbarIntent(intent);
    });
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    if (_initialized) {
      _shade.setVisible(false);
      // Child enter callbacks follow ours; ready need not repeat on reinsertion.
      final generation = _generation;
      async.Timer.run(() {
        if (_current(generation)) _activate();
      });
    }
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    if (!_initialized) {
      _shade = getNodeT<ColorRect>('Shade')!;
      _dialog = getNodeT<Panel>('Shade/Dialog')!;
      _name = _dialog.getNodeT<LineEdit>('Name')!;
      _discard = _dialog.getNodeT<CheckButton>('Discard')!;
      _feedback = _dialog.getNodeT<Label>('Feedback')!;
      _create = _dialog.getNodeT<Button>('Create')!;
      _cancel = _dialog.getNodeT<Button>('Cancel')!;
      _browser = getNodeT<DesignBrowser3D>('DesignBrowser')!;
      _initialized = true;
      _shade.setVisible(false);
      _create.setDisabled(true);
      _cancel.setDisabled(true);
    }
    _activate();
    resize(getViewport()!.getVisibleRect().size);
  }

  void _activate() {
    if (!_active || !_initialized || !_configured || _bound) return;
    final generation = _generation;
    final configuration = _configuration;
    if (configuration != null && !configuration.isNodeReady()) {
      if (_releaseReady == null) {
        final key = configuration.ready.connect(this, () {
          // Activation disconnects this key; finish the signal's synchronous
          // subscription iteration before changing its connections (0.11).
          async.scheduleMicrotask(() {
            if (_current(generation)) _activate();
          });
        });
        _releaseReady = () => configuration.ready.disconnect(key);
      }
      return;
    }
    _releaseReady?.call();
    _releaseReady = null;
    _bound = true;
    _bindSignals(generation);
    _bindChildren(generation);
    _bindToolbar();
    final cubit = _cubit;
    if (cubit != null && !cubit.isClosed) {
      _subscription = cubit.stream.listen((_) {
        if (_current(generation)) _renderCurrent();
      });
    }
    _renderCurrent();
    resize(getViewport()!.getVisibleRect().size);
  }

  void _connectButton(Button button, int generation, void Function() action) {
    final key = button.pressed.connect(this, () {
      if (_current(generation) &&
          !_projecting &&
          button.isVisibleInTree() &&
          !button.isDisabled()) {
        action();
      }
    });
    _disconnect.add(() => button.pressed.disconnect(key));
  }

  DesignCubit? get _newCubit {
    final cubit = _commandCubit;
    return cubit != null &&
            cubit.state.dialogOpen &&
            cubit.state.mode == DesignDialogMode.create &&
            !cubit.state.pending
        ? cubit
        : null;
  }

  void _dispatchNew(void Function(DesignCubit) action) {
    final cubit = _newCubit;
    if (cubit == null) return;
    action(cubit);
    _renderCurrent();
  }

  void _submitNew() => _dispatchNew((cubit) {
        if (cubit.state.canSubmit) async.unawaited(cubit.submit());
      });

  void _bindSignals(int generation) {
    _connectButton(_cancel, generation, () => _dispatchNew((c) => c.cancel()));
    _connectButton(_create, generation, _submitNew);
    final nameKey = _name.textChanged.connect(this, (value) {
      if (_current(generation) &&
          _name.isVisibleInTree() &&
          _name.isEditable()) {
        _dispatchNew((c) => c.changeName(value));
      }
    });
    _disconnect.add(() => _name.textChanged.disconnect(nameKey));
    final submitKey = _name.textSubmitted.connect(this, (_) {
      if (_current(generation) && _name.isVisibleInTree()) _submitNew();
    });
    _disconnect.add(() => _name.textSubmitted.disconnect(submitKey));
    final discardKey = _discard.toggled.connect(this, (approved) {
      if (_current(generation) &&
          _discard.isVisibleInTree() &&
          !_discard.isDisabled()) {
        _dispatchNew((c) {
          if (c.state.requiresDiscard) c.approveDiscard(approved);
        });
      }
    });
    _disconnect.add(() => _discard.toggled.disconnect(discardKey));
  }

  void _toolbarIntent(DesignToolbarIntent intent) {
    final cubit = _commandCubit;
    if (cubit == null || cubit.state.modalOpen || cubit.state.pending) return;
    switch (intent) {
      case DesignToolbarIntent.newDesign:
        cubit.open();
      case DesignToolbarIntent.open:
        if (cubit.supportsPersistence) async.unawaited(cubit.browseDesigns());
      case DesignToolbarIntent.save:
        if (cubit.state.active != null && cubit.state.canSave) {
          async.unawaited(cubit.save());
        }
      case DesignToolbarIntent.copyId:
        final id = cubit.state.active?.id;
        if (id != null && id.isNotEmpty) {
          DisplayServer.singleton.clipboardSet(id);
        }
        return;
    }
    _renderCurrent();
  }

  void _bindChildren(int generation) {
    DesignCubit? browserCubit() => _current(generation) ? _browserCubit : null;
    void configurationCommand(void Function(DesignCubit) action) {
      if (_current(generation)) _dispatchConfiguration(action);
    }

    _configuration?.configure(
      onTextChanged: (text) => configurationCommand((cubit) {
        if (!cubit.state.configurationDraft!.uncertain) {
          cubit.changeResourceConfigurationText(text);
        }
      }),
      onConsentChanged: (approved) => configurationCommand((cubit) {
        final draft = cubit.state.configurationDraft!;
        if (!draft.uncertain &&
            cubit.deploymentEnabled &&
            cubit.validDeploymentTarget) {
          cubit.approveDeployment(approved);
        }
      }),
      onSaveRequested: () => configurationCommand((cubit) {
        async.unawaited(cubit.saveResourceConfiguration());
      }),
      onDeployRequested: () => configurationCommand((cubit) {
        if (cubit.checksDeployment ||
            cubit.deploymentEnabled &&
                cubit.state.configurationDraft!.consent) {
          async.unawaited(cubit.deployResourceConfiguration());
        }
      }),
      onCancelRequested: () =>
          configurationCommand((cubit) => cubit.cancelResourceConfiguration()),
    );
    _browser.configure(
      onSearchChanged: (query) => browserCubit()?.searchDesigns(query),
      onDesignSelected: (id) {
        final cubit = browserCubit();
        cubit?.selectDesign(id);
        return cubit?.state.openId ?? '';
      },
      onPageStep: (step) {
        final cubit = browserCubit();
        if (cubit != null) {
          cubit.changeDesignPage(cubit.state.browser.page + step);
        }
      },
      onDiscardApprovalChanged: (approved) =>
          browserCubit()?.approveDiscard(approved),
      onSubmitRequested: () {
        final cubit = browserCubit();
        if (cubit != null && cubit.state.canSubmit) {
          async.unawaited(cubit.submit());
        }
      },
      onCancelRequested: () => browserCubit()?.cancel(),
      onRetryRequested: () {
        final cubit = browserCubit();
        if (cubit != null) async.unawaited(cubit.refreshDesigns());
      },
      onNewDesignRequested: () => browserCubit()?.open(),
      onRestoreOpenFocus: () {
        final cubit = _currentCubit;
        if (_current(generation) &&
            cubit != null &&
            !cubit.state.modalOpen &&
            !cubit.state.pending) {
          _toolbar?.focusOpen();
        }
      },
    );
  }

  bool handleInput(InputEvent? event) =>
      _canRender &&
      (_browser.isOpen
          ? _browser.handleInput(event)
          : (_configuration?.handleInput(event) ?? false));

  DesignCubit? get _browserCubit {
    final cubit = _commandCubit;
    return cubit != null &&
            cubit.state.dialogOpen &&
            cubit.state.mode == DesignDialogMode.open &&
            !cubit.state.pending
        ? cubit
        : null;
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
    if (!_canRender) return;
    final cubit = _cubit;
    // Getters read Cubit.state. Capture both synchronously from the live Cubit,
    // never mix a queued stream snapshot with capabilities for a newer draft.
    final state =
        cubit == null || cubit.isClosed ? const DesignState() : cubit.state;
    final capabilities = _capabilitiesFor(cubit);
    _configurationProjection = state;
    _configurationCapabilities = capabilities;
    _configuration?.render(state, capabilities);
  }

  void _dispatchConfiguration(void Function(DesignCubit) action) {
    final cubit = _commandCubit;
    if (cubit == null) return;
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

  void _renderCurrent() {
    if (!_canRender) return;
    final generation = _generation;
    final cubit = _cubit;
    final available = cubit != null && !cubit.isClosed;
    final state = available ? cubit.state : const DesignState();
    final blocked = state.modalOpen || state.pending;
    final opening = state.mode == DesignDialogMode.open;
    final activeText = state.active == null
        ? state.pending
            ? (state.status == DesignStatus.loading
                ? 'Opening Design…'
                : 'Creating Design…')
            : 'No active Design · Create or open a Design'
        : '${state.active!.name} · ${state.persistenceMessage}';
    _projecting = true;
    try {
      _toolbar?.render(DesignToolbarViewState(
        newEnabled: available && !blocked,
        openEnabled: available && cubit.supportsPersistence && !blocked,
        saveEnabled: state.active != null && state.canSave && !blocked,
        copyEnabled:
            state.active != null && state.active!.id.isNotEmpty && !blocked,
        saveText: state.saveUncertain ? 'Check Save' : 'Save',
        saveTooltip: state.persistenceMessage,
        activeText: activeText,
        activeTooltip: state.active == null
            ? activeText
            : '$activeText\nDesign ID: ${state.active!.id}',
        creationUnavailableReason: available
            ? null
            : 'Design creation is unavailable in this isolated preview.',
      ));
      if (!_current(generation)) return;
      final creating = state.dialogOpen && !opening;
      _shade.setVisible(creating);
      _browser.render(state);
      if (!_current(generation)) return;
      _renderConfiguration();
      _onModalChanged?.call(blocked);
      if (!_current(generation)) return;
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
      if (!state.modalOpen && _wasOpen) _toolbar?.focusNew();
      _wasOpen = creating;
    } finally {
      _projecting = false;
    }
  }

  void resize(Vector2 viewport) {
    if (!_active || !_initialized) return;
    _configuration?.resize(viewport);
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

  /// Releases presentation ownership only. The root keeps the hidden sibling
  /// for reuse; a transmitted request and shared recovery state remain untouched.
  void detach() {
    _generation++;
    _configured = false;
    _bound = false;
    _releaseReady?.call();
    _releaseReady = null;
    _releaseToolbar?.call();
    _releaseToolbar = null;
    for (final disconnect in _disconnect) {
      disconnect();
    }
    _disconnect.clear();
    _configuration?.detach();
    if (_initialized) _browser.detach();
    if (_active && _initialized) _shade.setVisible(false);
    _configuration = null;
    _configurationProjection = null;
    _configurationCapabilities = const ConfigurationCapabilities();
    _toolbar = null;
    _onModalChanged = null;
    _cubit = null;
    _wasOpen = false;
    _projecting = false;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) async.unawaited(subscription.cancel());
  }

  void dispose() => detach();

  @override
  void vExitTree() {
    detach();
    _active = false;
  }
}
