// Standalone production scene: deliberately no application bootstrap or DI setup.
// ignore_for_file: avoid_relative_lib_imports
import 'dart:async' as async;
import 'package:godot_dart/godot_dart.dart';
import '../godot_dart_scripts.g.dart';
import '../lib/core/di/service_locator.dart' as di;
import '../lib/domain/bloc/design/design_cubit.dart';
import '../lib/domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import '../lib/domain/models/design_browser_state.dart';
import '../lib/domain/models/design_summary.dart';
import '../lib/presentation/editor_3d/design_browser_3d.dart';

const _content = 'Dialog/Content';
const _id = '11111111-1111-4111-8111-111111111111';
void main() {
  populateScriptResolver();
  GD.print(Variant('BLACKSMITH_BROWSER_COMPONENT_READY'));
  if (Engine.singleton.isEditorHint()) return;
  async.Timer.run(() async {
    final tree = Engine.singleton.getMainLoop()! as SceneTree;
    try {
      await _run(tree);
      GD.print(Variant('BLACKSMITH_ISSUE97_COMPONENT_PASSED no_di=true '
          'intents_once=true projection_silent=true stable_rows=true stale_rows=true '
          'reconfigure=true reentries=3 recreate=true pending=true focus=true input=true'));
      tree.quit();
    } catch (error, stack) {
      GD.print(Variant('BLACKSMITH_ISSUE97_COMPONENT_FAILED $error\n$stack'));
      tree.quit(exitCode: 1);
    }
  });
}

Future<void> _run(SceneTree tree) async {
  void noDi() => _check(
      !di.sl.isRegistered<DesignCubit>() &&
          !di.sl.isRegistered<IsomapGridBloc>(),
      'No shared services instantiated.');
  noDi();
  final parent = tree.getCurrentScene()!;
  final packed = ResourceLoader.singleton
      .load('res://scenes/isometric_3d/design_browser.tscn')! as PackedScene;
  DesignBrowser3D instantiate() {
    final child = packed.instantiate()!.as<DesignBrowser3D>()!;
    parent.addChild(child);
    _check(child.isNodeReady() && !child.isVisible(),
        'Typed child starts hidden.');
    return child;
  }

  var browser = instantiate();
  Button button(String path) => browser.getNodeT<Button>('$_content/$path')!;
  Control rows() => browser.getNodeT<Control>('$_content/Scroll/Rows')!;
  Button row([int index = 0]) => rows().getNodeT<Button>('Row_$index')!;
  final entries = List<DesignSummary>.unmodifiable([
    DesignSummary(
        id: _id,
        name: 'Selected design',
        updatedAtUtc: DateTime.parse('2026-11-01T01:00:00+02:00')),
    const DesignSummary(id: '22222222-2222-4222-8222-222222222222', name: '')
  ]);
  var state = DesignState(
      dialogOpen: true,
      mode: DesignDialogMode.open,
      openId: _id,
      browser:
          DesignBrowserState(status: DesignListStatus.ready, entries: entries));
  final calls = <String, int>{};
  var obsolete = 0;
  void hit(String name) => calls.update(name, (n) => n + 1, ifAbsent: () => 1);
  void configure({bool old = false}) {
    void record(String name) {
      if (old) {
        obsolete++;
      } else {
        hit(name);
      }
    }

    browser.configure(
        onSearchChanged: (value) => record('search:$value'),
        onDesignSelected: (id) {
          record('select:$id');
          return state.openId;
        },
        onPageStep: (step) => record('page:$step'),
        onDiscardApprovalChanged: (approved) => record('discard:$approved'),
        onSubmitRequested: () => record('submit'),
        onCancelRequested: () => record('cancel'),
        onRetryRequested: () => record('retry'),
        onNewDesignRequested: () => record('new'),
        onRestoreOpenFocus: () => record('restore'));
  }

  browser.render(state);
  button('Footer/Cancel').pressed.emit();
  _check(calls.isEmpty && !browser.isOpen,
      'Unconfigured standalone scene is inert.');
  configure(old: true);
  configure();
  browser.render(state);
  await _frame(tree);
  _check(calls.isEmpty && obsolete == 0, 'Initial projection emits no intent.');
  final originalRow = row();
  final originalId = originalRow.getInstanceId();
  _check(
      originalRow.getNodeT<Label>('Margin/Content/Labels/Updated')!.getText() ==
          'Updated Oct 31, 2026',
      'Dates use UTC.');
  _check(
      row(1).getNodeT<Label>('Margin/Content/Labels/Name')!.getText() ==
              'Untitled design' &&
          row(1).getNodeT<Label>('Margin/Content/Labels/Updated')!.getText() ==
              'Update date unavailable',
      'Missing metadata keeps established fallbacks.');
  for (var i = 0; i < 2; i++) {
    originalRow.setPressedNoSignal(false);
    originalRow.pressed.emit();
    _check(originalRow.isPressed(),
        'Repeated native toggle restores accepted ID.');
  }
  _check(calls['select:$_id'] == 2, 'Exactly one callback per row press.');
  browser.render(state.copyWith(error: 'Unrelated feedback'));
  _check(row().getInstanceId() == originalId,
      'Unchanged entries retain native rows.');
  final search = browser.getNodeT<LineEdit>('$_content/Search')!;
  search.textChanged.emit('a');
  search.textSubmitted.emit('a');
  button('Footer/Open').pressed.emit();
  button('Heading/Close').pressed.emit();
  button('Footer/Cancel').pressed.emit();
  _check(calls['search:a'] == 1 && calls['submit'] == 2 && calls['cancel'] == 2,
      'Search, Enter, Open and both close buttons deliver once.');
  state = state.copyWith(requiresDiscard: true, discardApproved: true);
  browser.render(state);
  browser.getNodeT<CheckButton>('$_content/Discard')!.toggled.emit(false);
  _check(calls['discard:false'] == 1 && calls['discard:true'] == null,
      'Discard projection is silent and user toggle delivers once.');
  state = state.copyWith(status: DesignStatus.loading);
  browser.render(state);
  final beforePending = Map<String, int>.of(calls);
  button('Footer/Cancel').pressed.emit();
  button('Heading/Close').pressed.emit();
  button('Footer/Open').pressed.emit();
  originalRow.pressed.emit();
  search.textChanged.emit('forbidden');
  search.textSubmitted.emit('forbidden');
  final escape = InputEventKey()
    ..setPressed(true)
    ..setKeycode(Key.escape);
  _check(browser.handleInput(escape), 'Pending modal still consumes Escape.');
  _check(
      _same(calls, beforePending), 'Pending controls never dispatch commands.');
  state = state.copyWith(
      status: DesignStatus.editing,
      browser: const DesignBrowserState(
          status: DesignListStatus.failure,
          error: 'Unable to load Designs. Please retry.'));
  browser.render(state);
  originalRow.pressed.emit();
  _check(calls['select:$_id'] == 2 && rows().getChildCount() == 0,
      'Replaced native rows disconnect before queueFree.');
  button('Recovery/Retry').pressed.emit();
  _check(calls['retry'] == 1, 'Retry intent delivered once.');
  await _frame(tree);
  _check(!GD.isInstanceIdValid(originalId), 'Replaced rows are freed.');
  state = state.copyWith(
      browser: const DesignBrowserState(status: DesignListStatus.ready));
  browser.render(state);
  button('Recovery/NewDesign').pressed.emit();
  _check(calls['new'] == 1, 'Empty catalog exposes New intent once.');
  final many = List<DesignSummary>.unmodifiable(List.generate(
      125,
      (i) => DesignSummary(
          id: '44444444-4444-4444-8444-${i.toString().padLeft(12, '0')}',
          name: 'Project $i')));
  state = state.copyWith(
      browser: DesignBrowserState(
          status: DesignListStatus.ready, entries: many, page: 1),
      requiresDiscard: false);
  browser.render(state);
  _check(
      rows().getChildCount() == 50 &&
          !button('Pagination/Previous').isDisabled() &&
          !button('Pagination/Next').isDisabled(),
      'Middle page renders fifty rows.');
  button('Pagination/Previous').pressed.emit();
  button('Pagination/Next').pressed.emit();
  _check(calls['page:-1'] == 1 && calls['page:1'] == 1,
      'Page requests are relative intentions, each once.');
  final scroll = browser.getNodeT<ScrollContainer>('$_content/Scroll')!;
  await _frame(tree);
  row(49).grabFocus();
  await _frame(tree);
  final scrollBefore = scroll.getVScroll();
  browser.render(state.copyWith(error: 'Feedback only'));
  _check(row(49).hasFocus() && scroll.getVScroll() == scrollBefore,
      'Unchanged row projection retains focus and scroll.');
  state = state.copyWith(browser: state.browser.copyWith(page: 2));
  browser.render(state);
  _check(rows().getChildCount() == 25 && button('Pagination/Next').isDisabled(),
      'Final page stays bounded.');
  final oldOwnerCalls = Map<String, int>.of(calls);
  configure(old: true);
  configure();
  browser.render(state);
  button('Footer/Cancel').pressed.emit();
  _check(calls['cancel'] == oldOwnerCalls['cancel']! + 1 && obsolete == 0,
      'Reconfiguration replaces callbacks without reconnecting signals.');
  state = state.copyWith(
      browser:
          DesignBrowserState(status: DesignListStatus.ready, entries: entries),
      openId: _id);
  browser.render(state);
  search.grabFocus();
  final tab = InputEventKey()
    ..setPressed(true)
    ..setKeycode(Key.tab);
  _check(browser.handleInput(tab) && row().hasFocus(),
      'Delegated Tab follows visible controls.');
  tab.setShiftPressed(true);
  _check(browser.handleInput(tab) && search.hasFocus(),
      'Shift-Tab reverses focus.');
  tab.setEcho(true);
  _check(!browser.handleInput(tab) && search.hasFocus(),
      'Delegated handler leaves echoed keys to native controls.');
  _check(
      browser.handleInput(
              InputEventMouseMotion()..setPosition(Vector2(x: 0, y: 0))) &&
          browser.handleInput(InputEventMouseButton()
            ..setButtonIndex(MouseButton.wheelDown)
            ..setPosition(Vector2(x: 0, y: 0))),
      'Scrim consumes movement and wheel.');
  _check(
      !browser.handleInput(InputEventMouseMotion()
        ..setPosition(
            browser.getNodeT<Control>('Dialog')!.getGlobalRect().getCenter())),
      'Dialog controls retain native input.');
  final cancelBeforeEscape = calls['cancel']!;
  browser.handleInput(escape);
  _check(calls['cancel'] == cancelBeforeEscape + 1,
      'Escape delivers one local intent.');
  browser.render(state.copyWith(dialogOpen: false));
  _check(calls['restore'] == 1 && !browser.isOpen,
      'Close requests external focus restoration once.');
  browser.render(state.copyWith(dialogOpen: false));
  _check(calls['restore'] == 1,
      'Repeated closed projection does not steal focus.');
  for (var cycle = 0; cycle < 3; cycle++) {
    browser.render(state);
    final cancel = button('Footer/Cancel');
    final retainedId = browser.getInstanceId();
    final before = Map<String, int>.of(calls);
    parent.removeChild(browser);
    cancel.pressed.emit();
    browser.render(state);
    parent.addChild(browser);
    cancel.pressed.emit();
    _check(!browser.isOpen && _same(calls, before),
        'Exit clears owner callbacks; re-entry is inert until configured.');
    configure(old: true);
    configure();
    browser.render(state);
    cancel.pressed.emit();
    _check(
        browser.getInstanceId() == retainedId &&
            calls['cancel'] == before['cancel']! + 1 &&
            obsolete == 0,
        'Same instance reconnects exactly once without a second ready.');
  }
  final oldBrowserId = browser.getInstanceId();
  browser.detach();
  browser.queueFree();
  await _frame(tree);
  _check(!GD.isInstanceIdValid(oldBrowserId), 'Old component is freed.');
  // Late queued presentation calls must short circuit before touching FFI.
  browser.render(state);
  browser.resize();
  browser = instantiate();
  configure();
  browser.render(state);
  final count = calls['cancel']!;
  button('Footer/Cancel').pressed.emit();
  _check(calls['cancel'] == count + 1 && obsolete == 0,
      'Fresh instance uses fresh owner.');
  browser.queueFree();
  await _frame(tree);
  noDi();
}

bool _same(Map<String, int> a, Map<String, int> b) =>
    a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
void _check(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<void> _frame(SceneTree tree) async {
  await tree.processFrame.asFuture(tree.getRoot()!);
  await tree.processFrame.asFuture(tree.getRoot()!);
}
