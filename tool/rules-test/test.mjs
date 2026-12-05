import { initializeTestEnvironment, assertSucceeds, assertFails } from '@firebase/rules-unit-testing';
import { readFileSync } from 'fs';
import { fileURLToPath } from 'url';
import { setDoc, getDoc, doc, Timestamp } from 'firebase/firestore';

const env = await initializeTestEnvironment({
  projectId: 'demo-dayforge',
  // Resolved from this file, so it works from any working directory. The
  // emulator host/port come from FIRESTORE_EMULATOR_HOST (set by
  // `firebase emulators:exec`).
  firestore: { rules: readFileSync(
    fileURLToPath(new URL('../../firestore.rules', import.meta.url)), 'utf8') },
});
const me = env.authenticatedContext('u1').firestore();
const other = env.authenticatedContext('u2').firestore();
const anon = env.unauthenticatedContext().firestore();
const now = Timestamp.now();
const task = { title: 'T', startDate: '2026-07-13', durationDays: 7,
  status: 'active', createdAt: now, updatedAt: now };
const event = { taskId: 't1', dateKey: '2026-07-13', action: 'tick',
  source: 'today', tappedAt: now, tzOffsetMinutes: 330,
  countAfter: 1, completedAfter: false };
let failed = 0;
const check = async (name, p) => { try { await p; console.log('ok  ', name); }
  catch (e) { failed++; console.log('FAIL', name, e.message); } };

await check('owner writes a task',        assertSucceeds(setDoc(doc(me, 'users/u1/tasks/t1'), task)));
await check('owner writes a daily log',   assertSucceeds(setDoc(doc(me, 'users/u1/tasks/t1/daily_logs/2026-07-13'), { date: '2026-07-13', completed: true, count: 1, updatedAt: now })));
await check('owner writes settings',      assertSucceeds(setDoc(doc(me, 'users/u1/settings/app'), { defaultDurationDays: 21, themeMode: 'dark' })));
await check('owner writes profile',       assertSucceeds(setDoc(doc(me, 'users/u1'), { email: 'a@b.c', createdAt: now })));
await check('owner creates an event',     assertSucceeds(setDoc(doc(me, 'users/u1/completion_events/e1'), event)));
await check('event update is denied',     assertFails(setDoc(doc(me, 'users/u1/completion_events/e1'), { ...event, countAfter: 2 })));
await check('event with bad action',      assertFails(setDoc(doc(me, 'users/u1/completion_events/e2'), { ...event, action: 'explode' })));
await check('event with extra field',     assertFails(setDoc(doc(me, 'users/u1/completion_events/e3'), { ...event, junk: 1 })));
await check('task with 0 days',           assertFails(setDoc(doc(me, 'users/u1/tasks/t2'), { ...task, durationDays: 0 })));
await check('task with bad status',       assertFails(setDoc(doc(me, 'users/u1/tasks/t2'), { ...task, status: 'x' })));
await check('task with huge title',       assertFails(setDoc(doc(me, 'users/u1/tasks/t2'), { ...task, title: 'x'.repeat(300) })));
await check('unknown path is denied',     assertFails(setDoc(doc(me, 'users/u1/random/x'), { a: 1 })));
await check('other user cannot read',     assertFails(getDoc(doc(other, 'users/u1/tasks/t1'))));
await check('anonymous cannot read',      assertFails(getDoc(doc(anon, 'users/u1/tasks/t1'))));
await check('owner can read',             assertSucceeds(getDoc(doc(me, 'users/u1/tasks/t1'))));

await env.cleanup();
process.exit(failed ? 1 : 0);
