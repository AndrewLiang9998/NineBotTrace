'use strict';
// Execute the exact bundled script with deterministic browser primitives.
// This tests JS behavior; it does not pretend to be an iOS WebKit runtime test.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const html = fs.readFileSync(path.join(__dirname, '../App/Resources/ReturnKeyLab.html'), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
function page({failHistory = false} = {}) {
  let tick = 100, index = 0, timers = new Map(), timerID = 0;
  const messages = [], listeners = {}, entries = [];
  const node = {textContent: ''};
  const performance = {timeOrigin: 1700000000000, now: () => tick};
  const doc = {hidden: false, documentElement: {}, hasFocus: () => true,
    body: {focus() {}}, getElementById: () => node, addEventListener: (k, fn) => { listeners[k] = fn; }};
  const window = {__returnLabToken: 'test-document', PointerEvent: function() {},
    webkit: {messageHandlers: {returnLab: {postMessage: p => messages.push(p)}}},
    addEventListener: (k, fn) => { listeners[k] = fn; }};
  const emit = (kind, value = {}) => listeners[kind]?.({isTrusted: true, timeStamp: tick, ...value});
  const history = {
    get state() { return entries[index] || null; }, get length() { return entries.length; },
    replaceState(s) { if (failHistory) throw Error('unavailable'); entries[index] = s; },
    pushState(s) { entries.splice(index + 1); entries.push(s); index++; },
    back() { if (index > 0) { index--; /* explicit test delivery allows IPC delays */ } }
  };
  vm.runInNewContext(script, {window, document: doc, history, performance,
    Date: {now: () => performance.timeOrigin + tick},
    setTimeout: fn => { timers.set(++timerID, fn); return timerID; }, clearTimeout: id => timers.delete(id)});
  return {window, messages, history, emit, tick: t => { tick = t; },
    timers: () => { for (const fn of [...timers.values()]) fn(); timers.clear(); }};
}
let cases = 0;
function test(name, action) { action(); cases++; process.stdout.write('PASS ' + name + '\n'); }
test('fresh document supports all three double-click trials', () => {
  const p = page(); assert.equal(p.history.state.step, 16);
  for (let n = 0; n < 6; n++) { p.history.back(); p.emit('popstate'); }
  assert.equal(p.history.state.step, 10); assert.equal(p.messages.filter(m => m.kind === 'popstate').length, 6);
});
test('typing is not captured, navigation keeps trusted state and original timestamp', () => {
  const p = page(), before = p.messages.length;
  p.emit('keydown', {key: 'a'}); p.emit('keyup', {key: '7'}); p.emit('keydown', {key: '['});
  assert.equal(p.messages.length, before);
  p.tick(1000); p.emit('keydown', {key: 'BrowserBack', timeStamp: 200});
  assert.equal(p.messages.at(-1).eventEpochMilliseconds, 1700000000200);
  assert.equal(p.messages.at(-1).trusted, true); assert.equal(p.history.state.step, 16);
});
test('untrusted synthetic keys stay synthetic', () => {
  const p = page(); p.emit('keydown', {key: 'Escape', isTrusted: false});
  assert.equal(p.messages.at(-1).source, 'synthetic'); assert.equal(p.messages.at(-1).trusted, false);
});
test('command bracket is allowed without admitting other punctuation', () => {
  const p = page(); p.emit('keydown', {key: '[', metaKey: true});
  assert.equal(p.messages.at(-1).details.key, 'CommandBracketLeft');
});
test('software self-test remains isolated after timeout and delayed navigation', () => {
  const p = page(); assert.equal(p.window.returnLab.softwareBack(), true); p.timers();
  p.emit('popstate'); p.emit('hashchange'); p.emit('keydown', {key: 'BrowserBack'});
  assert(p.messages.slice(-3).every(m => m.source === 'softwareSelfTest'));
  assert.equal(p.window.returnLab.softwareBack(), false);
  assert.equal(page().messages.find(m => m.kind === 'ready').source, 'observedInput');
});
test('pointer movement is bounded independently of button reports', () => {
  const p = page(); p.emit('pointermove', {pointerType: 'mouse', buttons: 0});
  p.tick(110); p.emit('pointermove', {pointerType: 'mouse', buttons: 0});
  p.emit('pointerdown', {pointerType: 'mouse', button: 3, buttons: 8});
  p.tick(150); p.emit('pointermove', {pointerType: 'mouse', buttons: 8});
  assert.equal(p.messages.filter(m => m.kind === 'pointermove').length, 2);
  assert.equal(p.messages.filter(m => m.kind === 'pointerdown').length, 1);
});
test('history exhaustion is visible and never silently becomes another successful trial', () => {
  const p = page(); for (let n = 0; n < 16; n++) { p.history.back(); p.emit('popstate'); }
  assert.equal(p.messages.at(-1).kind, 'historyExhausted');
  assert.equal(p.window.returnLab.softwareBack(), false);
});
test('unsupported history is reported without throwing out of page startup', () => {
  const p = page({failHistory: true}); assert.equal(p.messages.at(-1).kind, 'historyUnavailable');
  p.emit('keydown', {key: 'Escape'}); assert.equal(p.messages.at(-1).kind, 'keydown');
});
test('additional non-text function keys and pointer motion stay distinct', () => {
  const p=page(); const before=p.messages.length;
  p.emit('keydown',{key:'Cancel'}); p.emit('keydown',{key:'Help'}); p.emit('keydown',{key:'a'});
  assert.equal(p.messages.length,before+2);
  p.tick(2000); p.emit('pointermove',{pointerType:'mouse',buttons:0});
  assert.equal(p.messages.at(-1).kind,'pointermove'); assert.equal(p.messages.at(-1).details.button,undefined);
});
process.stdout.write(cases + ' Web script behavior tests passed (synthetic DOM).\n');
