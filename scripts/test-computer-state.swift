// Run the real Grok Bot bridge expressions with DOM fixtures using macOS JavaScriptCore.
import Foundation
import JavaScriptCore

let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources/GrokBotHub/Runtime/GrokBotBridge.swift")
let source = try String(contentsOf: sourceURL, encoding: .utf8)
let context = JSContext()!
var failed = false
context.exceptionHandler = { _, exception in
    failed = true
    FileHandle.standardError.write(Data(("FAIL: \(exception?.toString() ?? "unknown JavaScript error")\n").utf8))
}
let report: @convention(block) (String) -> Void = { print($0) }
context.setObject(report, forKeyedSubscript: "report" as NSString)
context.setObject(source, forKeyedSubscript: "bridgeSource" as NSString)
context.evaluateScript(#"""
const stateJS = bridgeSource.split('private static let computerStateJS = """')[1].split('"""')[0];
const mainWindowJS = bridgeSource.split('static let isMainWindowJS = """')[1].split('"""')[0];
const paneNavigationJS = bridgeSource.split('private static let openComputerPaneJS = """')[1].split('"""')[0];
const clickJS = bridgeSource.split('private func clickIf(')[1].split('"""')[1];
const actionTarget = name => bridgeSource.split(`func ${name}(`)[1].match(/clickIf\("(.*?)"\)/s)[1];

function equal(actual, expected, label = '') {
  if (actual !== expected) throw new Error(`${label}: expected ${expected}, got ${actual}`);
}
function test(name, body) {
  body();
  report(`PASS ${name}`);
}

function button(text, disabled = false) {
  return {
    innerText: text, textContent: text, disabled, title: '', clicks: 0,
    getAttribute() { return null; },
    click() { this.clicks++; },
  };
}

function fixture({ pane = 'preview', text = '', open = button('打开电脑'), buttons = [], bar = true, body = '', hidden = false } = {}) {
  // 与浏览器一致：visibility: hidden 的元素 innerText 为空，textContent 仍在。
  const scope = {
    innerText: hidden ? '' : text,
    textContent: text,
    querySelectorAll() { return buttons; },
    querySelector(selector) { return selector === '.sand-computer-control-bar' && bar ? {} : null; },
  };
  const document = {
    body: { innerText: body },
    querySelector(selector) {
      if (selector === '.sand-computer-preview') return pane === 'preview' ? scope : null;
      if (selector === '.sand-computer-fullscreen') return pane === 'fullscreen' ? scope : null;
      if (selector === '.sand-computer-preview__open') return pane === 'preview' ? open : null;
      return null;
    },
  };
  return {
    state: () => new Function('document', `${stateJS}; return state;`)(document),
    click: name => new Function('document', `return (${clickJS
      .replace('\\(Self.computerStateJS)', stateJS)
      .replace('\\(target)', actionTarget(name))})`)(document),
  };
}

test('recognizes preview and fullscreen without reading unrelated chat text', () => {
  equal(fixture({ body: 'Computer is asleep，正在唤醒' }).state(), 'awake');
  equal(fixture({ pane: 'fullscreen', text: '仅观看\n取得控制权' }).state(), 'awake');
  equal(fixture({ pane: 'fullscreen', text: 'Watching\nTake control', bar: false }).state(), 'awake');
  equal(fixture({ pane: 'fullscreen', bar: false }).state(), 'unrecognizedFullscreen');
  equal(fixture({ pane: 'none' }).state(), 'notShown');
});

test('recognizes sleep, startup, paused screen and failures in supported languages', () => {
  const cases = [
    ['电脑正在休眠', 'asleep'], ['電腦正在休眠', 'asleep'], ['Computer is asleep', 'asleep'],
    ['正在唤醒', 'waking'], ['正在設定', 'waking'], ['Starting desktop', 'waking'], ['Connecting', 'waking'],
    ['屏幕已暂停', 'away'], ['螢幕已暫停', 'away'], ['Screen paused', 'away'],
    ['无法连接', 'unreachable'], ['無法連上', 'unreachable'], ["Couldn't reach computer", 'unreachable'],
    ['电脑正在重建', 'paused'], ['電腦已暫時暫停', 'paused'], ['Computer is temporarily paused', 'paused'],
    ['在此设备上运行', 'onDevice'], ['在此裝置上執行', 'onDevice'], ['Works on this device', 'onDevice'],
  ];
  for (const [text, expected] of cases) {
    for (const pane of ['preview', 'fullscreen']) {
      equal(fixture({ pane, text, bar: false, open: null }).state(), expected, `${pane}: ${text}`);
    }
  }
  equal(fixture({ pane: 'none', body: 'Computer is temporarily paused' }).state(), 'paused');
});

test('only clicks an enabled wake button while asleep', () => {
  const wake = button('唤醒电脑');
  const asleep = fixture({ open: wake });
  equal(asleep.state(), 'asleep');
  equal(asleep.click('clickWakeComputer'), true);
  equal(wake.clicks, 1);
  const disabled = button('Wake computer', true);
  const waking = fixture({ open: disabled });
  equal(waking.state(), 'waking');
  equal(waking.click('clickWakeComputer'), false);
  equal(disabled.clicks, 0);
  const open = button('打开电脑');
  equal(fixture({ open }).click('clickWakeComputer'), false);
  equal(open.clicks, 0);
});

test('retry stays inside the computer pane and respects disabled controls', () => {
  for (const label of ['重试', '重試', '再試一次', 'Retry', 'Try again']) {
    const retry = button(label);
    equal(fixture({ text: '无法连接', buttons: [retry] }).click('clickRetry'), true);
    equal(retry.clicks, 1);
  }
  const retry = button('Retry', true);
  equal(fixture({ buttons: [retry] }).click('clickRetry'), false);
  equal(fixture({ pane: 'none', buttons: [button('Retry')] }).click('clickRetry'), false);
});

test('fullscreen recovery only exits the computer fullscreen', () => {
  const exit = button('退出全屏');
  equal(fixture({ pane: 'fullscreen', buttons: [exit] }).click('exitComputerFullscreen'), true);
  equal(exit.clicks, 1);
  equal(fixture({ buttons: [exit] }).click('exitComputerFullscreen'), false);
  equal(exit.clicks, 1);
});

test('reads the kept-alive computer view while Grok Bot hides it', () => {
  const hidden = options => fixture({ pane: 'fullscreen', hidden: true, ...options });
  equal(hidden({ text: '仅观看取得控制权' }).state(), 'awake');
  equal(hidden({ text: '电脑正在休眠' }).state(), 'asleep');
  equal(hidden({ text: '无法连接' }).state(), 'unreachable');
  equal(hidden({ text: '屏幕已暂停' }).state(), 'away');
  equal(hidden({ text: '正在唤醒' }).state(), 'waking');
});

test('only the main window is used for automation', () => {
  const isMain = window => new Function('window', `return (${mainWindowJS});`)(window);
  const flags = overrides => ({
    sandCallBar: { isCallBar: false }, sandSpotlight: { isSpotlight: false },
    sandFloatingPrompt: { isFloatingPrompt: false }, sandPopout: { agentId: null }, ...overrides,
  });
  equal(isMain(flags()), true);
  equal(isMain({}), true, '旧版没有这些标记');
  equal(isMain(flags({ sandCallBar: { isCallBar: true } })), false);
  equal(isMain(flags({ sandSpotlight: { isSpotlight: true } })), false);
  equal(isMain(flags({ sandFloatingPrompt: { isFloatingPrompt: true } })), false);
  equal(isMain(flags({ sandPopout: { agentId: 'a1' } })), false);
});

function navigateComputer(tabs, unrelated = [], { row = null, details = null } = {}) {
  const document = {
    querySelectorAll(selector) {
      return selector.startsWith('.sand-info-pane ') ? tabs : [...tabs, ...unrelated];
    },
    querySelector(selector) {
      if (selector === '.sand-info-pane button[data-details-pane="bot-computer"]') return row;
      if (selector === '.sand-chat-header__computer[aria-expanded="false"]') return details;
      return null;
    },
  };
  return new Function('document', `return (${paneNavigationJS});`)(document);
}

function tab(text, controls = '', disabled = false, ariaDisabled = false) {
  const element = button(text, disabled);
  element.getAttribute = name => name === 'aria-controls' ? controls
    : name === 'aria-disabled' && ariaDisabled ? 'true' : null;
  return element;
}

test('computer navigation uses the panel target even when its label changes', () => {
  const computer = tab('Rechner', '_r_29_-overview-panel-computer');
  const overview = tab('详情', '_r_29_-overview-panel-overview');
  equal(navigateComputer([overview, computer]), true);
  equal(computer.clicks, 1);
  equal(overview.clicks, 0);
});

test('computer navigation supports localized tabs and ignores unrelated controls', () => {
  for (const label of ['电脑', '電腦', 'Computer']) {
    const computer = tab(label);
    equal(navigateComputer([computer]), true);
    equal(computer.clicks, 1);
  }
  const unrelated = tab('Computer');
  equal(navigateComputer([tab('资料库')], [unrelated]), false);
  equal(unrelated.clicks, 0);
});

test('computer navigation does not click unavailable or disabled tabs', () => {
  equal(navigateComputer([]), false);
  for (const computer of [tab('电脑', '', true), tab('Computer', '', false, true)]) {
    equal(navigateComputer([computer]), false);
    equal(computer.clicks, 0);
  }
});

test('computer navigation uses the details row when there is no computer tab', () => {
  const overview = tab('', '_r_dd_-overview-panel-overview');
  const row = button('电脑');
  equal(navigateComputer([overview], [], { row }), true);
  equal(row.clicks, 1);
  equal(overview.clicks, 0);
  const disabled = button('电脑', true);
  equal(navigateComputer([overview], [], { row: disabled }), false);
  equal(disabled.clicks, 0);
});

test('computer navigation expands collapsed details and asks to be retried', () => {
  const details = button('查看对话详情');
  equal(navigateComputer([], [], { details }), false);
  equal(details.clicks, 1);
  const row = button('电脑');
  const expanded = button('查看对话详情');
  equal(navigateComputer([], [], { row, details: expanded }), true);
  equal(expanded.clicks, 0);
});

"""#)
if failed { exit(1) }
