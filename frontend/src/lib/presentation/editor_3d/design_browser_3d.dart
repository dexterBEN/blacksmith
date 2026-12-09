import 'dart:ffi';
import 'dart:math' as math;
import 'package:collection/collection.dart';
import 'package:godot_dart/godot_dart.dart';
import '../../domain/bloc/design/design_cubit.dart'
    show DesignState, DesignDialogMode;
import '../../domain/models/design_browser_state.dart';
import '../../domain/models/design_summary.dart';

part 'design_browser_3d.g.dart';

/// Scene-local projection and native connectivity. The coordinator owns all
/// commands, shared state and external focus restoration.
@GodotScript()
class DesignBrowser3D extends Control {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<DesignBrowser3D> get sTypeInfo =>
      _$DesignBrowser3DTypeInfo();
  @override
  ExtensionTypeInfo<DesignBrowser3D> get typeInfo => sTypeInfo;
  @pragma('vm:entry-point')
  DesignBrowser3D() : super();
  @pragma('vm:entry-point')
  DesignBrowser3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  // Public full paths remain integration-test addresses. Private paths are
  // relative to this Control; the component never resolves application nodes.
  static const root = 'DesignLayer/DesignControls/DesignBrowser';
  static const _dialogPath = 'Dialog';
  static const dialog = '$root/$_dialogPath';
  static const _contentPath = 'Dialog/Content';
  static const content = '$root/$_contentPath';
  static const _searchPath = 'Dialog/Content/Search';
  static const search = '$root/$_searchPath';
  static const _rowsPath = 'Dialog/Content/Scroll/Rows';
  static const rows = '$root/$_rowsPath';
  static const _closePath = 'Dialog/Content/Heading/Close';
  static const close = '$root/$_closePath';
  static const _cancelPath = 'Dialog/Content/Footer/Cancel';
  static const cancel = '$root/$_cancelPath';
  static const _confirmPath = 'Dialog/Content/Footer/Open';
  static const confirm = '$root/$_confirmPath';
  static const _retryPath = 'Dialog/Content/Recovery/Retry';
  static const retry = '$root/$_retryPath';
  static const _newDesignPath = 'Dialog/Content/Recovery/NewDesign';
  static const newDesign = '$root/$_newDesignPath';
  static const _previousPath = 'Dialog/Content/Pagination/Previous';
  static const previous = '$root/$_previousPath';
  static const _nextPath = 'Dialog/Content/Pagination/Next';
  static const next = '$root/$_nextPath';
  static const _discardPath = 'Dialog/Content/Discard';
  static const discard = '$root/$_discardPath';

  late final Control _dialog, _rows;
  late final LineEdit _search;
  late final CheckButton _discard;
  final _buttons = <String, Button>{};
  final _staticDisconnect = <void Function()>[];
  final _rowDisconnect = <void Function()>[];
  List<DesignSummary>? _rendered;
  DesignState? _state;
  bool _active = false, _initialized = false, _configured = false;
  bool _projecting = false, _wasOpen = false;
  void Function(String)? _onSearchChanged;
  String Function(String)? _onDesignSelected;
  void Function(int)? _onPageStep;
  void Function(bool)? _onDiscardApprovalChanged;
  void Function()? _onSubmitRequested,
      _onCancelRequested,
      _onRetryRequested,
      _onNewDesignRequested,
      _onRestoreOpenFocus;

  bool get isOpen => _active && _configured && isVisibleInTree();
  bool get _canDeliver =>
      _active &&
      _initialized &&
      _configured &&
      !_projecting &&
      _state?.dialogOpen == true &&
      _state?.mode == DesignDialogMode.open;
  Control _control(String path) => getNodeT<Control>(path)!;
  Button _button(String path) => getNodeT<Button>(path)!;

  /// Parent configuration follows child ready. A selection request returns
  /// the live accepted ID, keeping same-row toggles highlighted even when the
  /// Cubit suppresses an identical state. Page steps are relative intentions;
  /// the owner derives their target from its current state, not our snapshot.
  void configure({
    required void Function(String) onSearchChanged,
    required String Function(String) onDesignSelected,
    required void Function(int) onPageStep,
    required void Function(bool) onDiscardApprovalChanged,
    required void Function() onSubmitRequested,
    required void Function() onCancelRequested,
    required void Function() onRetryRequested,
    required void Function() onNewDesignRequested,
    required void Function() onRestoreOpenFocus,
  }) {
    if (!_active || !_initialized) return;
    _onSearchChanged = onSearchChanged;
    _onDesignSelected = onDesignSelected;
    _onPageStep = onPageStep;
    _onDiscardApprovalChanged = onDiscardApprovalChanged;
    _onSubmitRequested = onSubmitRequested;
    _onCancelRequested = onCancelRequested;
    _onRetryRequested = onRetryRequested;
    _onNewDesignRequested = onNewDesignRequested;
    _onRestoreOpenFocus = onRestoreOpenFocus;
    _configured = true;
    _bindSignals();
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    if (_initialized) {
      setVisible(false);
      _bindSignals();
    }
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    _dialog = _control(_dialogPath);
    _rows = _control(_rowsPath);
    _search = getNodeT<LineEdit>(_searchPath)!;
    _discard = getNodeT<CheckButton>(_discardPath)!;
    _initialized = true;
    setVisible(false);
    _bindSignals();
  }

  void _connectButton(String path, void Function() action) {
    final button = _button(path);
    final key = button.pressed.connect(this, () {
      if (_canDeliver && button.isVisibleInTree() && !button.isDisabled()) {
        action();
      }
    });
    _staticDisconnect.add(() => button.pressed.disconnect(key));
  }

  void _bindSignals() {
    if (_staticDisconnect.isNotEmpty) return;
    for (final path in [_cancelPath, _closePath]) {
      _connectButton(path, () => _onCancelRequested?.call());
    }
    _connectButton(_confirmPath, () => _onSubmitRequested?.call());
    _connectButton(_retryPath, () => _onRetryRequested?.call());
    _connectButton(_newDesignPath, () => _onNewDesignRequested?.call());
    _connectButton(_previousPath, () => _onPageStep?.call(-1));
    _connectButton(_nextPath, () => _onPageStep?.call(1));
    final searchKey = _search.textChanged.connect(this, (value) {
      if (_canDeliver && _search.isEditable()) _onSearchChanged?.call(value);
    });
    _staticDisconnect.add(() => _search.textChanged.disconnect(searchKey));
    final submitKey = _search.textSubmitted.connect(this, (_) => _submit());
    _staticDisconnect.add(() => _search.textSubmitted.disconnect(submitKey));
    final discardKey = _discard.toggled.connect(this, (approved) {
      if (_canDeliver && _discard.isVisibleInTree() && !_discard.isDisabled()) {
        _onDiscardApprovalChanged?.call(approved);
      }
    });
    _staticDisconnect.add(() => _discard.toggled.disconnect(discardKey));
    final sizeKey = _dialog.minimumSizeChanged.connect(this, resize);
    _staticDisconnect.add(() => _dialog.minimumSizeChanged.disconnect(sizeKey));
  }

  void _submit() {
    if (_canDeliver && !_button(_confirmPath).isDisabled()) {
      _onSubmitRequested?.call();
    }
  }

  void _disconnectRows() {
    for (final disconnect in _rowDisconnect) {
      disconnect();
    }
    _rowDisconnect.clear();
  }

  void _clearRows() {
    _disconnectRows();
    for (final row in _buttons.values) {
      _rows.removeChild(row);
      row.queueFree();
    }
    _buttons.clear();
  }

  /// Detach ownership before coordinator subscription cancellation. Retained
  /// native rows have no callbacks and an invalidated cache: the first new
  /// owner projection rebuilds them safely, outside tree-exit traversal.
  void detach() {
    _configured = false;
    _onSearchChanged = null;
    _onDesignSelected = null;
    _onPageStep = null;
    _onDiscardApprovalChanged = null;
    _onSubmitRequested = null;
    _onCancelRequested = null;
    _onRetryRequested = null;
    _onNewDesignRequested = null;
    _onRestoreOpenFocus = null;
    _state = null;
    _rendered = null;
    _wasOpen = false;
    for (final disconnect in _staticDisconnect) {
      disconnect();
    }
    _staticDisconnect.clear();
    _disconnectRows();
    if (_active && _initialized) setVisible(false);
  }

  @override
  void vExitTree() {
    detach();
    _active = false;
  }

  void render(DesignState state) {
    if (!_active || !_initialized || !_configured) return;
    _state = state;
    _projecting = true;
    try {
      final open = state.dialogOpen && state.mode == DesignDialogMode.open;
      setVisible(open);
      if (!open) {
        if (_wasOpen && !state.modalOpen && !state.pending) {
          _onRestoreOpenFocus?.call();
        }
        _wasOpen = false;
        return;
      }
      final browser = state.browser;
      final entries = browser.pageEntries;
      if (!const ListEquality<DesignSummary>().equals(entries, _rendered)) {
        _clearRows();
        getNodeT<ScrollContainer>('$_contentPath/Scroll')!.setVScroll(0);
        for (var index = 0; index < entries.length; index++) {
          final entry = entries[index];
          final row = _button('RowTemplate').duplicate()! as Button;
          row
            ..setName('Row_$index')
            ..setVisible(true);
          row
              .getNodeT<Label>('Margin/Content/Labels/Name')!
              .setText(entry.displayName);
          final date = _date(entry.updatedAtUtc);
          row.getNodeT<Label>('Margin/Content/Labels/Updated')!.setText(date);
          row.setTooltipText('${entry.displayName}\n$date');
          _rows.addChild(row);
          _buttons[entry.id] = row;
          final key = row.pressed.connect(this, () {
            if (!_canDeliver ||
                !identical(_buttons[entry.id], row) ||
                !row.isVisibleInTree() ||
                row.isDisabled()) {
              return;
            }
            final selected = _onDesignSelected?.call(entry.id);
            // A repeated native toggle can clear its highlight without causing
            // a new Cubit emission. Correct it using the owner's live selection.
            if (_canDeliver) _syncSelection(selected ?? _state!.openId);
          });
          _rowDisconnect.add(() => row.pressed.disconnect(key));
        }
        _rendered = List.unmodifiable(entries);
      }
      _syncSelection(state.openId);
      for (final row in _buttons.values) {
        row.setDisabled(state.pending);
      }
      if (_search.getText() != browser.query) _search.setText(browser.query);
      _search.setEditable(
        !state.pending && browser.status != DesignListStatus.failure,
      );
      final ready = browser.status == DesignListStatus.ready;
      final failed = browser.status == DesignListStatus.failure;
      final matches = browser.matches.length;
      final status = state.pending
          ? 'Opening Design… Your current workspace is preserved.'
          : failed
              ? browser.error ?? 'Unable to load Designs. Please retry.'
              : !ready
                  ? 'Loading designs…'
                  : browser.entries.isEmpty
                      ? 'No designs available'
                      : matches == 0
                          ? 'No matching designs'
                          : '';
      getNodeT<Label>('$_contentPath/Status')!
        ..setText(status)
        ..setTooltipText(status)
        ..setVisible(status.isNotEmpty);
      _button(_retryPath)
        ..setVisible(failed)
        ..setDisabled(state.pending);
      _button(_newDesignPath)
        ..setVisible(ready && browser.entries.isEmpty)
        ..setDisabled(state.pending);
      _control(
        '$_contentPath/Recovery',
      ).setVisible(failed || ready && browser.entries.isEmpty);
      getNodeT<Label>('$_contentPath/Pagination/Count')!.setText(
        !ready
            ? ''
            : browser.pageCount > 1
                ? '${browser.page * DesignBrowserState.pageSize + 1}–${math.min((browser.page + 1) * DesignBrowserState.pageSize, matches)} of $matches designs'
                : '$matches ${matches == 1 ? "design" : "designs"} available',
      );
      _button(_previousPath)
        ..setVisible(browser.pageCount > 1)
        ..setDisabled(state.pending || browser.page == 0);
      _button(_nextPath)
        ..setVisible(browser.pageCount > 1)
        ..setDisabled(state.pending || browser.page + 1 >= browser.pageCount);
      _discard
        ..setVisible(state.requiresDiscard)
        ..setDisabled(state.pending)
        ..setPressedNoSignal(state.discardApproved);
      final error = state.error;
      getNodeT<Label>('$_contentPath/Feedback')!
        ..setText(error ?? '')
        ..setTooltipText(error ?? '')
        ..setVisible(error != null);
      _button(_confirmPath)
        ..setDisabled(!state.canSubmit)
        ..setText(state.pending ? 'Opening…' : 'Open Design');
      _button(_cancelPath).setDisabled(state.pending);
      _button(_closePath).setDisabled(state.pending);
      resize();
      if (!_wasOpen) _search.grabFocus();
      _wasOpen = true;
    } finally {
      _projecting = false;
    }
  }

  void _syncSelection(String id) {
    for (final entry in _buttons.entries) {
      entry.value.setPressedNoSignal(entry.key == id);
    }
  }

  static String _date(DateTime? value) {
    if (value == null) return 'Update date unavailable';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final utc = value.toUtc();
    return 'Updated ${months[utc.month - 1]} ${utc.day}, ${utc.year}';
  }

  void resize() {
    if (!_active || !_initialized) return;
    final viewport = getViewport()!.getVisibleRect().size;
    final width = math.min(600.0, viewport.x - 32);
    final height = math.min(560.0, viewport.y - 32);
    _dialog
      ..setSize(Vector2(x: width, y: height))
      ..setPosition(
        Vector2(x: (viewport.x - width) / 2, y: (viewport.y - height) / 2),
      );
  }

  bool handleInput(InputEvent? event) {
    if (!isOpen) return false;
    if (event is InputEventKey && event.isPressed() && !event.isEcho()) {
      if (event.getKeycode() == Key.escape) {
        if (!_button(_cancelPath).isDisabled()) _onCancelRequested?.call();
        return true;
      }
      final candidates = <Control>[
        _button(_closePath),
        _search,
        ..._buttons.values,
        _button(_previousPath),
        _button(_nextPath),
        _button(_retryPath),
        _button(_newDesignPath),
        _discard,
        _button(_cancelPath),
        _button(_confirmPath),
      ];
      final focus = candidates
          .where(
            (c) =>
                c.isVisibleInTree() &&
                c.getFocusMode() != ControlFocusMode.focusNone &&
                (c is! BaseButton || !c.isDisabled()) &&
                (c is! LineEdit || c.isEditable()),
          )
          .toList();
      final current = focus.indexWhere((c) => c.hasFocus());
      if (event.getKeycode() == Key.tab) {
        if (focus.isNotEmpty) {
          final next = current < 0
              ? (event.isShiftPressed() ? focus.length - 1 : 0)
              : (current + (event.isShiftPressed() ? -1 : 1)) % focus.length;
          focus[next].grabFocus();
        }
        return true;
      }
      if (current < 0) {
        if (focus.isNotEmpty) focus.first.grabFocus();
        return true;
      }
    }
    if (event is InputEventMouseButton) {
      return !_dialog.getGlobalRect().hasPoint(event.getPosition());
    }
    if (event is InputEventMouseMotion) {
      return !_dialog.getGlobalRect().hasPoint(event.getPosition());
    }
    return false;
  }
}
