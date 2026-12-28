import assert from 'node:assert/strict';
import test from 'node:test';
import { directionsUrl } from '../../promo/promoText.ts';
import {
  activitiesFor, activityLabel, daypart, placeLists, placesFor, STAY_FILTERS, stayCodeFromPath, stayHeading, stayWhen, swipeable, SWIPE_LIMIT, travelText,
  type StayActivity, type StayPlace,
} from '../../stay/stayText.ts';
import { stayLink } from '../goLinks.ts';

const zone = 'America/New_York';
const now = new Date('2026-12-28T23:00:00Z');
const at = (hours: number) => new Date(now.getTime() + hours * 3_600_000).toISOString();
const near = { address: '1 Main St', lat: 33.78, lng: -84.38, miles: 0.4, minutes: 9, mode: 'walk' as const, photoUrl: null, action: null };
const activity = (over: Partial<StayActivity>): StayActivity => ({
  ...near, id: 'a', source: 'promo', kind: 'dj', title: 'DJ Kay', details: null, venueName: 'Bar One', groups: ['events', 'drinks'],
  startsAt: at(-1), endsAt: at(3), timeKnown: true, timeZone: zone, price: null, moreDates: 0, ...over,
});
const place = (id: string, category: string, miles: number, groups: StayPlace['groups']): StayPlace => ({ ...near, id, name: id, category, miles, groups });

test('only a stay path opens the page, and its link is not on the App Clip\'s address', () => {
  assert.equal(stayCodeFromPath('/stay/ABCD2345'), 'ABCD2345');
  assert.equal(stayCodeFromPath('/stay/abcd2345/'), 'ABCD2345');
  for (const bad of ['/stay/', '/stay', '/stay/a/b', '/stay/a.b', '/stays/a', '/']) assert.equal(stayCodeFromPath(bad), null, bad);
  assert.equal(stayLink('ABCD2345'), 'https://go.bytspot.app/stay/ABCD2345');
});

test('the heading follows the clock at the stay', () => {
  const part = (iso: string) => daypart(new Date(iso), zone);
  assert.deepEqual(['2026-12-28T09:59:00Z', '2026-12-28T10:00:00Z', '2026-12-28T15:59:00Z', '2026-12-28T16:00:00Z', '2026-12-28T21:59:00Z', '2026-12-28T22:00:00Z'].map(part),
    ['evening', 'morning', 'morning', 'afternoon', 'afternoon', 'evening']);
  assert.equal(stayHeading('Midtown', 'evening'), 'Tonight in Midtown');
  assert.equal(stayHeading('Midtown', 'morning'), 'This morning in Midtown');
  assert.equal(stayHeading('Midtown', 'morning', 'eat'), 'This morning in Midtown');
  // Asking for the other half of the day never sits under the wrong time.
  assert.equal(stayHeading('Midtown', 'morning', 'night'), 'Night spots in Midtown');
  assert.equal(stayHeading('Midtown', 'evening', 'day'), 'Day spots in Midtown');
});

test('a time says what is known, and never claims a start that was not listed', () => {
  assert.equal(stayWhen(activity({}), now), 'On now · until 9 PM');
  assert.equal(stayWhen(activity({ startsAt: at(1) }), now), 'Tonight · 7 PM');
  assert.equal(stayWhen(activity({ startsAt: at(1) }), new Date('2026-12-28T15:00:00Z')), 'Tonight · 7 PM');
  assert.equal(stayWhen(activity({ startsAt: '2026-12-28T19:00:00Z' }), new Date('2026-12-28T15:00:00Z')), 'Today · 2 PM');
  assert.equal(stayWhen(activity({ startsAt: at(25) }), now), 'Tue, Dec 29 · 7 PM');
  assert.equal(stayWhen(activity({ startsAt: at(25), timeKnown: false }), now), 'Tue, Dec 29');
  assert.equal(travelText(near), '0.4 mi · about 9 min walk');
  assert.equal(travelText({ miles: 0, minutes: 1, mode: 'walk' }), 'Under 0.1 mi · about 1 min walk');
  assert.equal(activityLabel({ source: 'ticketmaster', kind: 'sports' }), 'Sports');
  assert.equal(activityLabel({ source: 'ticketmaster', kind: 'event' }), 'Event');
  assert.equal(activityLabel({ source: 'promo', kind: 'food' }), 'Food special');
});

test('a promo stays until it ends, and a ticketed show goes once it starts', () => {
  const list = [activity({ id: 'on' }), activity({ id: 'ended', endsAt: at(0) }), activity({ id: 'started', source: 'ticketmaster', endsAt: null }), activity({ id: 'later', source: 'ticketmaster', startsAt: at(1), endsAt: null, groups: ['events'] })];
  assert.deepEqual(activitiesFor(list, 'all', now).map((a) => a.id), ['on', 'later']);
  assert.deepEqual(activitiesFor(list, 'drinks', now).map((a) => a.id), ['on']);
  assert.deepEqual(activitiesFor(list, 'eat', now), []);
});

test('with 200 venues, ten are swiped through, one for each venue, in the order given', () => {
  const list = Array.from({ length: 200 }, (_, i) => activity({ id: `${i}`, venueName: `Venue ${i}` }));
  list.splice(1, 0, activity({ id: 'again', venueName: 'VENUE - 0' }));
  assert.deepEqual(swipeable(list).map((a) => a.id), ['0', '1', '2', '3', '4', '5', '6', '7', '8', '9']);
  assert.equal(swipeable(list).length, SWIPE_LIMIT);
  assert.equal(list.length, 201, 'the rest stay for See all');
});

test('places that suit the time of day lead, then the nearest', () => {
  const list = [place('steak', 'restaurant', 0.1, ['eat']), place('bar', 'bar', 0.2, ['drinks']), place('coffee', 'coffee', 0.3, ['eat']), place('park', 'park', 0.6, ['day'])];
  const ids = (filter: Parameters<typeof placesFor>[1], part: Parameters<typeof placesFor>[2]) => placesFor(list, filter, part).map((p) => p.id);
  assert.deepEqual(ids('all', 'morning'), ['coffee', 'park', 'steak', 'bar']);
  assert.deepEqual(ids('all', 'evening'), ['steak', 'bar', 'coffee', 'park']);
  assert.deepEqual(ids('eat', 'morning'), ['coffee', 'steak']);
  assert.deepEqual(ids('day', 'evening'), ['park']);
});

test('night spots have a filter, and by day they follow the places for now', () => {
  assert.ok(STAY_FILTERS.some(([id, label]) => id === 'night' && label === 'Night Spots'));
  const list = [place('club', 'club', 1.2, ['drinks', 'events', 'night']), place('steak', 'restaurant', 0.1, ['eat']), place('bar', 'bar', 0.2, ['drinks', 'night']), place('coffee', 'coffee', 0.3, ['eat'])];
  const lists = (filter: Parameters<typeof placeLists>[1], part: Parameters<typeof placeLists>[2]) => placeLists(list, filter, part).map(({ title, places }) => [title, places.map((p) => p.id)]);
  assert.deepEqual(lists('all', 'morning'), [['Places nearby', ['coffee', 'steak']], ['For tonight', ['bar', 'club']]]);
  assert.deepEqual(lists('all', 'afternoon'), [['Places nearby', ['steak', 'coffee']], ['For tonight', ['bar', 'club']]]);
  assert.deepEqual(lists('all', 'evening'), [['Places nearby', ['steak', 'bar', 'club', 'coffee']]], 'at night they are already among the first');
  assert.deepEqual(lists('night', 'morning'), [['Places nearby', ['bar', 'club']]]);
  assert.deepEqual(activitiesFor([activity({ id: 'dj', groups: ['events', 'night'] }), activity({ id: 'brunch', groups: ['eat', 'day'] })], 'night', now).map((a) => a.id), ['dj']);
});

test('directions open the phone\'s own maps', () => {
  const venue = { name: 'Bar & Grill', address: '1 Main St', lat: 33.78, lng: -84.38 };
  assert.equal(directionsUrl(venue, true), 'https://maps.apple.com/?q=Bar%20%26%20Grill%2C%201%20Main%20St&ll=33.78,-84.38');
  assert.equal(directionsUrl(venue, false), 'https://www.google.com/maps/search/?api=1&query=Bar%20%26%20Grill%2C%201%20Main%20St');
  assert.equal(directionsUrl({ ...venue, address: null }, false), 'https://www.google.com/maps/search/?api=1&query=Bar%20%26%20Grill');
});
