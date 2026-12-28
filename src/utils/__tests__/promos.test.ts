import assert from 'node:assert/strict';
import test from 'node:test';
import { localInput, promoSave, type PromoDraft } from '../../admin/promoForm.ts';
import { promoIdFromPath, promoKindLabel, promoTime, promoWeekly, promoWhen } from '../../promo/promoText.ts';

const now = new Date('2027-01-15T20:00:00Z');
const zone = 'America/New_York';

test('times read at the venue, not on the reader\'s clock', () => {
  assert.equal(promoTime('2027-01-16T03:00:00Z', zone), '10 PM');
  assert.equal(promoTime('2027-01-16T02:30:00Z', zone), '9:30 PM');
  const promo = { startsAt: '2027-01-16T03:00:00Z', endsAt: '2027-01-16T07:00:00Z', timeZone: zone };
  assert.equal(promoWhen(promo, now), 'Today · 10 PM–2 AM');
  assert.equal(promoWhen(promo, new Date('2027-01-16T04:00:00Z')), 'On now · 10 PM–2 AM');
  assert.equal(promoWhen(promo, new Date('2027-01-10T04:00:00Z')), 'Fri, Jan 15 · 10 PM–2 AM');
});

test('a weekly promo says its day and its last date, at the venue', () => {
  // Fridays at 10 PM; the last one ends at 2 AM on Saturday, May 22.
  const friday = { startsAt: '2027-02-27T03:00:00Z', endsAt: '2027-02-27T07:00:00Z', timeZone: zone };
  assert.equal(promoWeekly(friday, '2027-05-22T06:00:00Z'), 'Every Friday until May 21');
  assert.equal(promoKindLabel('event'), 'Event');
});

test('only a promo path opens the page', () => {
  assert.equal(promoIdFromPath('/promo/cm5abc_1-x'), 'cm5abc_1-x');
  assert.equal(promoIdFromPath('/promo/cm5abc/'), 'cm5abc');
  for (const bad of ['/promo/', '/promo/a/b', '/promo/a.b', '/promos/a', '/']) assert.equal(promoIdFromPath(bad), null, bad);
});

test('a promo is sent once every answer is there', () => {
  const at = (hours: number) => localInput(new Date(now.getTime() + hours * 3_600_000).toISOString());
  const draft: PromoDraft = { venueId: 'v1', venueName: 'Bar One', kind: 'dj', title: ' DJ Kay ', details: ' ', starts: at(7), ends: at(11), action: 'none', actionUrl: 'https://left.over', repeats: false };
  const problem = (over: Partial<PromoDraft>) => { const r = promoSave({ ...draft, ...over }, now); return 'problem' in r ? r.problem : null; };
  assert.deepEqual(promoSave(draft, now), { value: { venueId: 'v1', kind: 'dj', title: 'DJ Kay', startsAt: '2027-01-16T03:00:00.000Z', endsAt: '2027-01-16T07:00:00.000Z', action: 'none', repeats: false } });
  assert.equal((promoSave({ ...draft, repeats: true }, now) as { value: { repeats: boolean } }).value.repeats, true);
  assert.match(problem({ venueId: '' })!, /place/);
  assert.match(problem({ ends: at(6) })!, /after the start/);
  assert.match(problem({ starts: at(-5), ends: at(-1) })!, /passed/);
  assert.match(problem({ ends: at(24) })!, /16 hours/);
  assert.match(problem({ action: 'tickets', actionUrl: 'tix.example' })!, /https/);
  assert.equal(problem({ action: 'tickets' }), null);
});
