import assert from 'node:assert/strict';
import test from 'node:test';
import { PLAYS_KEPT, promoLink, queuePlay, slideAfter, slidesFor, withoutSent, type TvPlay, type TvPromo } from '../../tv/tvLoop.ts';

const now = new Date('2027-01-16T03:00:00Z');
const promo = (id: string, from: number, to: number): TvPromo => ({
  id, kind: 'dj', title: id, details: null, timeZone: 'America/New_York', photoUrl: null, actionLabel: null,
  startsAt: new Date(now.getTime() + from * 3_600_000).toISOString(), endsAt: new Date(now.getTime() + to * 3_600_000).toISOString(),
});
const keys = (promos: TvPromo[]) => slidesFor(promos, now).map((slide) => slide.key);
const play = (n: number): TvPlay => ({ playId: `play-${n}`, promoId: 'a', startedAt: now.toISOString(), durationMs: 15_000 });

test('the loop drops ended promos, even offline, and is never empty', () => {
  assert.deepEqual(keys([promo('ended', -4, 0), promo('on', -1, 2)]), ['on', 'bytspot']);
  assert.deepEqual(keys([]), ['bytspot']);
});

test('coming up shows only when more than one promo is still ahead', () => {
  assert.deepEqual(keys([promo('on', -1, 2), promo('next', 20, 24)]), ['on', 'next', 'bytspot']);
  assert.deepEqual(keys([promo('next', 20, 24), promo('later', 44, 48)]), ['next', 'later', 'coming-up', 'bytspot']);
});

test('the loop goes round, and starts again when the slide it was on has gone', () => {
  const slides = slidesFor([promo('a', -1, 2), promo('b', -1, 2)], now);
  assert.equal(slideAfter(slides, null).key, 'a');
  assert.equal(slideAfter(slides, 'a').key, 'b');
  assert.equal(slideAfter(slides, 'bytspot').key, 'a');
  assert.equal(slideAfter(slides, 'ended').key, 'a');
});

test('plays wait until they are sent, and the queue has a limit', () => {
  const queue = [play(1), play(2), play(3)];
  assert.deepEqual(withoutSent(queue, [play(1), play(2)]), [play(3)]);
  const full = Array.from({ length: PLAYS_KEPT }, (_, n) => play(n));
  const next = queuePlay(full, play(PLAYS_KEPT));
  assert.equal(next.length, PLAYS_KEPT);
  assert.equal(next[0].playId, 'play-1');
});

test('the QR link marks the scan as coming from a TV', () => {
  assert.equal(promoLink('cm5'), 'https://go.bytspot.app/promo/cm5?s=tv');
});
