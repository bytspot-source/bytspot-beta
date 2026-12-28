import assert from 'node:assert/strict';
import test from 'node:test';
import {
  bandActivationProblems,
  demoConsoleTransport,
  httpConsoleTransport,
  partyTableDraftProblems,
  partyTableTimes,
  patchDraftProblems,
  readBandSerial,
  readPassCode,
  reviveBand,
  reviveBandAtDoor,
  reviveBands,
  reviveAnalytics,
  reviveBooking,
  reviveBookings,
  reviveEarnings,
  revivePartyInvites,
  revivePatch,
  revivePatches,
  revivePayouts,
  reviveSlots,
  reviveTeam,
  reviveTicket,
  reviveTickets,
  safeDashboardUrl,
  sameLocalDay,
  ticketDraftProblems,
  activityDraftProblems,
  reviveActivities,
  reviveActivity,
  type ActivityDraft,
} from '../consoleTransport.ts';
import type { AuthorizedFetch } from '../setupTransport.ts';

function stubFetch(reply: (path: string, init?: RequestInit) => { status: number; body: unknown }) {
  const calls: { path: string; init?: RequestInit }[] = [];
  const authorized: AuthorizedFetch = async (path, init) => {
    calls.push({ path, init });
    const { status, body } = reply(path, init);
    return new Response(status === 204 ? null : JSON.stringify(body), { status });
  };
  return { authorized, calls };
}

test('a team keeps only the fields the console shows', () => {
  const team = reviveTeam({
    seats: [
      {
        id: 'seat_1',
        personId: 'p_1',
        email: 'a@example.com',
        role: 'staff',
        state: 'INVITED',
        invitedAt: '2026-10-01T00:00:00Z',
        inviteExpired: true,
        locationIds: ['loc_1', 7],
        bookableIds: 'nope',
        refreshToken: 'must not survive',
      },
    ],
    canInvite: ['staff', 3],
  });
  assert.equal(team.seats[0].inviteExpired, true);
  assert.deepEqual(team.seats[0].locationIds, ['loc_1']);
  assert.deepEqual(team.seats[0].bookableIds, []);
  assert.equal('refreshToken' in team.seats[0], false);
  assert.deepEqual(team.canInvite, ['staff']);
});

test('slots with an unreadable start are dropped rather than drawn at the epoch', () => {
  const slots = reviveSlots({
    window: { id: 'win_1', title: 'Table', weekdays: [5], openMins: 1080, closeMins: 1320, quantity: 2, published: true },
    timezone: 'America/New_York',
    slots: [
      { startsAt: '2026-10-02T22:00:00Z', startMins: 1080, weekday: 5, state: 'OPEN', quantity: 2, committed: 1, remaining: 1 },
      { startsAt: 'garbage', state: 'OPEN' },
    ],
  });
  assert.equal(slots.slots.length, 1);
  assert.equal(slots.slots[0].remaining, 1);
  assert.equal(slots.window.published, true);
});

test('no offers reads as no win rate, not zero', () => {
  assert.equal(reviveAnalytics({ winRate: null }).winRate, null);
  assert.equal(reviveAnalytics({ winRate: 40 }).winRate, 40);
});

test('check-in counts read through, and an older server reads as none', () => {
  const analytics = reviveAnalytics({ checkIns: 12, checkInGuests: 9 });
  assert.equal(analytics.checkIns, 12);
  assert.equal(analytics.checkInGuests, 9);
  assert.equal(reviveAnalytics({}).checkIns, 0);
  assert.equal(reviveAnalytics({}).checkInGuests, 0);
});

test('payout lines default to completed and keep their currency', () => {
  const payouts = revivePayouts({
    payout: { reference: 'acct_1', status: 'active', last4: '4242' },
    totals: { netCents: 900, feeCents: 100, bookings: 1, refunds: 0 },
    lines: [{ id: 'chk_1', title: 'Table', paidAt: '2026-10-01T00:00:00Z', status: 'weird', amountCents: 1000, currency: 'usd' }],
  });
  assert.equal(payouts.payout?.status, 'active');
  assert.equal(payouts.lines[0].status, 'completed');
  assert.equal(revivePayouts({ payout: { status: 'active' } }).payout, undefined);
});

test('only an https Stripe link opens', () => {
  assert.equal(safeDashboardUrl('https://connect.stripe.com/express/abc'), 'https://connect.stripe.com/express/abc');
  assert.equal(safeDashboardUrl('http://connect.stripe.com/x'), undefined);
  assert.equal(safeDashboardUrl('https://stripe.com.evil.example/x'), undefined);
  assert.equal(safeDashboardUrl('javascript:alert(1)'), undefined);
});

test('the http transport sends to the API paths and surfaces its reasons', async () => {
  const { authorized, calls } = stubFetch((path) =>
    path === '/vendor/seats' ? { status: 403, body: { blockers: ['Your role cannot hand out that seat'] } } : { status: 200, body: { days: 7 } },
  );
  const api = httpConsoleTransport(authorized);
  const invite = await api.invite({ email: 'a@example.com', role: 'owner', locationIds: [], bookableIds: [] });
  assert.equal(invite.status, 403);
  assert.deepEqual(invite.blockers, ['Your role cannot hand out that seat']);
  assert.equal((await api.analytics(7)).value?.days, 7);
  await api.moveSlot('win 1', new Date('2026-10-02T22:00:00Z'), 'BLOCK_SLOT');
  assert.deepEqual(
    calls.map((call) => call.path),
    ['/vendor/seats', '/vendor/analytics?days=7', '/vendor/windows/win%201/slots'],
  );
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), { startsAt: '2026-10-02T22:00:00.000Z', operation: 'BLOCK_SLOT' });
});

test('a dashboard link that is not Stripe is treated as a failure', async () => {
  const { authorized } = stubFetch(() => ({ status: 200, body: { url: 'https://evil.example/' } }));
  assert.equal((await httpConsoleTransport(authorized).payoutDashboard()).value, undefined);
});

test('the demo team starts empty and removing a seat drops it', async () => {
  const demo = demoConsoleTransport();
  assert.equal((await demo.team()).value?.seats.length, 0);
  const invited = await demo.invite({ email: 'a@example.com', role: 'staff', locationIds: [], bookableIds: [] });
  const id = invited.value!.seats[0].id;
  assert.equal((await demo.moveSeat(id, 'REVOKE_SEAT')).value?.seats.length, 0);
});

test('a booking keeps only what the console shows, and unknown states read as closed', () => {
  const booking = reviveBooking({
    id: 'off_1',
    title: 'Chef counter',
    where: 'Main room',
    locationId: 'loc_1',
    startsAt: '2026-10-02T23:00:00Z',
    durationMins: 90,
    partySize: 2,
    guestName: 'Ada',
    priceCents: 4000,
    payAt: 'bytspot',
    paid: 'paid',
    state: 'upcoming',
    pass: 'ISSUED',
    passCode: 'ABCD2345',
    guestEmail: 'ada@example.com',
  });
  assert.equal(booking?.guestName, 'Ada');
  assert.equal(booking?.paid, 'paid');
  assert.equal(booking && 'passCode' in booking, false);
  assert.equal(booking && 'guestEmail' in booking, false);

  assert.equal(booking?.kind, 'booking');
  assert.equal(reviveBooking({ id: 'ord_1', kind: 'ticket', startsAt: '2026-10-02T23:00:00Z' })?.kind, 'ticket');

  const odd = reviveBooking({ id: 'off_2', startsAt: '2026-10-02T23:00:00Z', state: 'weird', pass: 'weird', paid: 'weird' });
  assert.equal(odd?.state, 'past');
  assert.equal(odd?.pass, 'REVOKED');
  assert.equal(odd?.paid, 'at_venue');

  assert.equal(reviveBooking({ id: 'off_3', startsAt: 'garbage' }), undefined);
  assert.equal(reviveBookings({ bookings: [{ id: 'x', startsAt: 'garbage' }, { id: 'y', startsAt: '2026-10-02T23:00:00Z' }] }).length, 1);
});

test('earnings drop days that are not dates', () => {
  const earnings = reviveEarnings({
    days: 7,
    totals: { appNetCents: 4500, venueCents: 4000, bookings: 2 },
    daily: [{ date: '2026-10-01', appNetCents: 4500, bookings: 1 }, { date: '<script>', venueCents: 1 }],
    upcomingVenueCents: 8000,
  });
  assert.equal(earnings.daily.length, 1);
  assert.equal(earnings.totals.feeCents, 0);
  assert.equal(earnings.upcomingVenueCents, 8000);
});

test('a pass reads the same typed or scanned, and anything else is refused', () => {
  assert.equal(readPassCode('abcd-2345'), 'ABCD2345');
  assert.equal(readPassCode('BYTSPOT-PASS:ABCD2345'), 'ABCD2345');
  assert.equal(readPassCode('https://bytspot.app/p/ABCD2345'), undefined);
  assert.equal(readPassCode(''), undefined);
});

test('today is the place\'s today', () => {
  const lateEvening = new Date('2026-10-02T03:30:00Z');
  const nextMorning = new Date('2026-10-02T14:00:00Z');
  assert.equal(sameLocalDay(lateEvening, nextMorning, 'America/New_York'), false);
  assert.equal(sameLocalDay(lateEvening, nextMorning, 'UTC'), true);
});

test('bookings, check-in, passes and earnings go to their API paths', async () => {
  const { authorized, calls } = stubFetch((path) =>
    path === '/vendor/passes/verify'
      ? { status: 404, body: { blockers: ['No booking here has that pass'] } }
      : { status: 200, body: { bookings: [], booking: { id: 'off 1', startsAt: '2026-10-02T23:00:00Z', state: 'checked_in' } } },
  );
  const api = httpConsoleTransport(authorized);
  assert.deepEqual((await api.bookings('past')).value, []);
  assert.equal((await api.moveBooking('off 1', 'CHECK_IN')).value?.state, 'checked_in');
  assert.deepEqual((await api.verifyPass('ABCD2345')).blockers, ['No booking here has that pass']);
  await api.earnings(90);
  assert.deepEqual(
    calls.map((call) => call.path),
    ['/vendor/bookings?when=past', '/vendor/bookings/off%201/state', '/vendor/passes/verify', '/vendor/earnings?days=90'],
  );
  assert.deepEqual(JSON.parse(String(calls[1].init?.body)), { operation: 'CHECK_IN' });
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), { code: 'ABCD2345' });
});

test('the demo build has no bookings and knows no passes', async () => {
  const demo = demoConsoleTransport();
  assert.deepEqual((await demo.bookings('upcoming')).value, []);
  assert.equal((await demo.verifyPass('ABCD2345')).status, 404);
  assert.equal((await demo.earnings(7)).value?.days, 7);
});

test('a patch is kept only with a real code and an https link', () => {
  const base = { id: 'pat_1', code: 'ABCD2345', url: 'https://bytspot.app/at/ABCD2345', label: 'Front door', place: 'Main room', locationId: 'loc_1', scans: 3 };
  const patch = revivePatch({ ...base, kind: 'partner', partnerName: 'Hotel Indigo', createdBySeatId: 'seat_1' });
  assert.equal(patch?.kind, 'partner');
  assert.equal(patch?.partnerName, 'Hotel Indigo');
  assert.equal(patch?.scans, 3);
  assert.equal(patch && 'createdBySeatId' in patch, false);
  assert.equal(revivePatch({ ...base, kind: 'weird' })?.kind, 'patch');
  assert.equal(revivePatch({ ...base, url: 'javascript:alert(1)' }), undefined);
  assert.equal(revivePatch({ ...base, url: 'http://bytspot.app/at/ABCD2345' }), undefined);
  assert.equal(revivePatch({ ...base, code: 'abc' }), undefined);
  assert.equal(revivePatches({ patches: [base, { ...base, id: '' }] }).length, 1);
});

test('a patch needs a place and a label, and a partner link a partner', () => {
  assert.deepEqual(patchDraftProblems({ kind: 'patch', locationId: 'loc_1', label: 'Door' }), []);
  assert.deepEqual(patchDraftProblems({ kind: 'patch', locationId: '', label: ' ' }), ['Choose one of your places', 'Say where it goes']);
  assert.deepEqual(patchDraftProblems({ kind: 'partner', locationId: 'loc_1', label: 'Desk' }), ['Name the partner']);
});

test('patches go to their API paths, and a partner name is sent only for a partner', async () => {
  const { authorized, calls } = stubFetch(() => ({
    status: 200,
    body: { patches: [], patch: { id: 'pat_1', code: 'ABCD2345', url: 'https://bytspot.app/at/ABCD2345' } },
  }));
  const api = httpConsoleTransport(authorized);
  assert.deepEqual((await api.patches('partner')).value, []);
  assert.equal((await api.createPatch({ kind: 'patch', locationId: 'loc_1', label: ' Door ', partnerName: 'Ignored' })).value?.code, 'ABCD2345');
  assert.equal((await api.archivePatch('pat 1', 'patch')).value, true);
  assert.deepEqual(
    calls.map((call) => call.path),
    ['/vendor/patches?kind=partner', '/vendor/patches', '/vendor/patches/pat%201/archive'],
  );
  assert.deepEqual(JSON.parse(String(calls[1].init?.body)), { kind: 'patch', locationId: 'loc_1', label: 'Door' });
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), { kind: 'patch' });
});

test('a band number reads the same typed, scanned or tapped', () => {
  for (const raw of ['BYT424-0301', ' byt424-0301 ', 'BYT424-0301-b', 'https://bytspot.app/BYT424-0301', 'bytspot.app/BYT424-0301-G', 'https://bytspot.app/BYT424?patchId=BYT424-0301']) {
    assert.equal(readBandSerial(raw), 'BYT424-0301', raw);
  }
  for (const raw of ['', 'BYT424', 'BYT424-0301-X', 'https://bytspot.app/at/ABCD2345']) {
    assert.equal(readBandSerial(raw), undefined, raw);
  }
});

test('a band is kept only with an id and a readable number, and unknown values are dropped', () => {
  const base = { id: 'band_1', serial: 'BYT424-0301', state: 'active', tier: 'black', place: 'Main room', locationId: 'loc_1', activatedBySeatId: 'seat_1' };
  const band = reviveBand(base);
  assert.equal(band?.tier, 'black');
  assert.equal(band?.state, 'active');
  assert.equal(band && 'activatedBySeatId' in band, false);
  assert.equal(reviveBand({ ...base, state: 'weird', tier: 'gold' })?.state, 'assigned');
  assert.equal(reviveBand({ ...base, tier: 'gold' })?.tier, undefined);
  assert.equal(reviveBand({ ...base, serial: 'table 4' }), undefined);
  assert.equal(reviveBands({ bands: [base, { ...base, id: '' }] }).length, 1);
  assert.equal(band?.form, 'band', 'a band from before types existed reads as a band');
  assert.equal(reviveBand({ ...base, form: 'key_fob' })?.form, 'key_fob');
  assert.equal(reviveBand({ ...base, form: 'wristwatch' })?.form, 'band');
  assert.equal(reviveBand({ ...base, form: 'card', linkedUntil: '2026-10-21T11:00:00.000Z' })?.linkedUntil?.toISOString(), '2026-10-21T11:00:00.000Z');
});

test('activating needs a number and a place, and a tier only for a band', () => {
  assert.deepEqual(bandActivationProblems({ band: 'https://bytspot.app/BYT424-0301', form: 'band', locationId: 'loc_1', tier: 'green' }), []);
  assert.deepEqual(bandActivationProblems({ band: 'table 4', form: 'band', locationId: '', tier: 'green' }), [
    'Enter a band number like BYT424-0301, or scan the band',
    'Choose one of your places',
  ]);
  assert.deepEqual(bandActivationProblems({ band: 'BYT424-0301', form: 'band', locationId: 'loc_1' }), ['Choose a tier for the band']);
  assert.deepEqual(bandActivationProblems({ band: 'BYT424-0301', form: 'epoxy', locationId: 'loc_1' }), []);
});

test('bands go to their API paths, and a cleared code is sent as null', async () => {
  const band = { id: 'band_1', serial: 'BYT424-0301', state: 'active', tier: 'green' };
  const { authorized, calls } = stubFetch(() => ({ status: 200, body: { bands: [band], band, alreadyActive: true } }));
  const api = httpConsoleTransport(authorized);
  assert.equal((await api.bands()).value?.length, 1);
  assert.equal((await api.activateBand({ band: ' BYT424-0301 ', form: 'band', locationId: 'loc_1', tier: 'green', vendorCode: ' ' })).value?.alreadyActive, true);
  assert.equal((await api.editBand('band 1', { tier: 'black', vendorCode: '' })).value?.serial, 'BYT424-0301');
  assert.equal((await api.markBandLost('band_1')).value?.id, 'band_1');
  await api.activateBand({ band: 'BYT424-0302', form: 'epoxy', locationId: 'loc_1', vendorCode: 'Table 4' });
  await api.editBand('band_1', { form: 'key_fob' });
  assert.deepEqual(
    calls.map((call) => call.path),
    ['/vendor/bands', '/vendor/bands/activate', '/vendor/bands/band%201', '/vendor/bands/band_1/lost', '/vendor/bands/activate', '/vendor/bands/band_1'],
  );
  assert.deepEqual(JSON.parse(String(calls[1].init?.body)), { band: 'BYT424-0301', form: 'band', locationId: 'loc_1', tier: 'green' });
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), { tier: 'black', vendorCode: null });
  assert.deepEqual(JSON.parse(String(calls[4].init?.body)), { band: 'BYT424-0302', form: 'epoxy', locationId: 'loc_1', vendorCode: 'Table 4' });
  assert.deepEqual(JSON.parse(String(calls[5].init?.body)), { form: 'key_fob' });
});

test('the demo build holds no bands', async () => {
  const demo = demoConsoleTransport();
  assert.deepEqual((await demo.bands()).value, []);
  assert.equal((await demo.activateBand({ band: 'BYT424-0301', form: 'band', locationId: 'loc_1', tier: 'green' })).status, 404);
});

test('a ticket is kept only with an id, readable times and an https link', () => {
  const base = { id: 'tix_1', locationId: 'loc_1', place: 'Main room', title: 'Sunday buffet', details: '', startsAt: '2026-10-18T17:00:00.000Z', endsAt: '2026-10-18T21:00:00.000Z', timezone: 'America/New_York', priceCents: 4500, quantity: 80, sold: 3, state: 'on_sale', url: 'https://beta.bytspot.com/?ticket=tix_1', createdBySeatId: 'seat_1' };
  const ticket = reviveTicket(base);
  assert.equal(ticket?.state, 'on_sale');
  assert.equal(ticket?.details, undefined);
  assert.equal(ticket && 'createdBySeatId' in ticket, false);
  assert.equal(reviveTicket({ ...base, state: 'weird' })?.state, 'ended');
  assert.equal(reviveTicket({ ...base, url: 'javascript:alert(1)' }), undefined);
  assert.equal(reviveTicket({ ...base, startsAt: 'soon' }), undefined);
  assert.equal(reviveTickets({ tickets: [base, { ...base, id: '' }] }).length, 1);
});

test('putting a date on sale needs a place, a name, a date, times, a price and a cap', () => {
  const draft = { locationId: 'loc_1', title: 'Sunday buffet', date: '2026-10-18', startTime: '13:00', endTime: '17:00', priceCents: 4500, quantity: 80 };
  assert.deepEqual(ticketDraftProblems(draft), []);
  assert.deepEqual(ticketDraftProblems({ ...draft, startTime: '20:00', endTime: '01:00' }), []);
  assert.deepEqual(ticketDraftProblems({ locationId: '', title: ' ', date: '', startTime: '', endTime: '17:00', priceCents: 50, quantity: 0 }), [
    'Choose one of your places',
    'Name the date, like Sunday buffet',
    'Choose a date',
    'Choose when it starts and ends',
    'Charge at least $1',
    'Sell between 1 and 2000',
  ]);
});

test('tickets go to their API paths with trimmed fields', async () => {
  const ticket = { id: 'tix_1', startsAt: '2026-10-18T17:00:00.000Z', endsAt: '2026-10-18T21:00:00.000Z', state: 'on_sale', url: 'https://beta.bytspot.com/?ticket=tix_1' };
  const { authorized, calls } = stubFetch(() => ({ status: 200, body: { tickets: [ticket], ticket } }));
  const api = httpConsoleTransport(authorized);
  assert.equal((await api.tickets()).value?.length, 1);
  assert.equal((await api.createTicket({ locationId: 'loc_1', title: ' Brunch ', details: ' ', date: '2026-10-18', startTime: '13:00', endTime: '17:00', priceCents: 4500, quantity: 80 })).value?.id, 'tix_1');
  assert.equal((await api.editTicket('tix 1', { priceCents: 5000 })).value?.id, 'tix_1');
  assert.equal((await api.withdrawTicket('tix_1')).value?.id, 'tix_1');
  assert.deepEqual(
    calls.map((call) => call.path),
    ['/vendor/tickets', '/vendor/tickets', '/vendor/tickets/tix%201', '/vendor/tickets/tix_1/withdraw'],
  );
  assert.deepEqual(JSON.parse(String(calls[1].init?.body)), { locationId: 'loc_1', title: 'Brunch', date: '2026-10-18', startTime: '13:00', endTime: '17:00', priceCents: 4500, quantity: 80 });
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), { priceCents: 5000 });
});

test('party requests keep only open asks with readable times', () => {
  const party = { id: 'party_1', title: 'Rooftop', startsAt: '2026-10-31T02:00:00.000Z', endsAt: '2026-10-31T08:00:00.000Z', venueName: 'The Roof', hostName: '', ended: false };
  const rows = revivePartyInvites({
    invites: [
      { id: 'inv_1', state: 'ACCEPTED', note: '', party, liveSessions: 2, owedCents: 36000 },
      { id: 'inv_2', state: 'DECLINED', party },
      { id: 'inv_3', state: 'PENDING', party: { ...party, startsAt: 'soon' } },
    ],
  });
  assert.deepEqual(rows.map((row) => [row.id, row.state, row.liveSessions, row.owedCents, row.note, row.party.hostName]), [
    ['inv_1', 'ACCEPTED', 2, 36000, undefined, 'A Bytspot host'],
  ]);
});

test('party tables send instants, roll a past-midnight end to the next day, and surface every refused field', async () => {
  const times = partyTableTimes({ date: '2026-10-30', startTime: '22:00', endTime: '02:00' });
  assert.ok(times && times.endsAt.getTime() - times.startsAt.getTime() === 4 * 60 * 60 * 1000);
  const draft = { name: ' Front booth ', kind: 'table' as const, date: '2026-10-30', startTime: '22:00', endTime: '02:00', bottleCount: 2, bottleTerms: 'minimum' as const, priceCents: 40000, quantity: 3 };
  assert.deepEqual(partyTableDraftProblems(draft), []);
  assert.ok(partyTableDraftProblems({ ...draft, bottleCount: 0 }).some((problem) => problem.includes('minimum')));

  const session = { id: 'ses_1', name: 'Front booth', kind: 'table', startsAt: times!.startsAt.toISOString(), endsAt: times!.endsAt.toISOString(), bottleCount: 2, bottleTerms: 'minimum', priceCents: 40000, quantity: 3, committed: 0 };
  const { authorized, calls } = stubFetch((path, init) => {
    if (path.endsWith('/accept')) return { status: 200, body: { id: 'inv 1', state: 'ACCEPTED' } };
    if (init?.method === 'DELETE') return { status: 204, body: null };
    if (path.includes('party_2')) return { status: 422, body: { error: 'Session refused', issues: [{ field: 'name', message: 'Name taken' }, { field: 'quantity', message: 'Too many' }] } };
    return { status: init?.method === 'POST' ? 201 : 200, body: init?.method === 'POST' ? session : { sessions: [session], invites: [] } };
  });
  const api = httpConsoleTransport(authorized);
  assert.equal((await api.answerPartyInvite('inv 1', 'accept')).value, 'ACCEPTED');
  assert.equal((await api.partyTables('party_1')).value?.length, 1);
  assert.equal((await api.addPartyTable('party_1', draft)).value?.id, 'ses_1');
  assert.deepEqual((await api.addPartyTable('party_2', draft)).blockers, ['Name taken', 'Too many']);
  assert.equal((await api.withdrawPartyTable('ses_1')).value, true);

  assert.deepEqual(calls.map((call) => [call.init?.method, call.path]), [
    ['POST', '/vendor/party-invites/inv%201/accept'],
    ['GET', '/vendor/parties/party_1/sessions'],
    ['POST', '/vendor/parties/party_1/sessions'],
    ['POST', '/vendor/parties/party_2/sessions'],
    ['DELETE', '/vendor/sessions/ses_1'],
  ]);
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), {
    name: 'Front booth', kind: 'table', startsAt: times!.startsAt.toISOString(), endsAt: times!.endsAt.toISOString(),
    bottleCount: 2, bottleTerms: 'minimum', priceCents: 40000, quantity: 3,
  });
});

test('the demo build has no party requests', async () => {
  const demo = demoConsoleTransport();
  assert.deepEqual((await demo.partyInvites()).value, []);
  assert.equal((await demo.answerPartyInvite('inv_1', 'accept')).status, 404);
});

test('the demo build sells no tickets', async () => {
  const demo = demoConsoleTransport();
  assert.deepEqual((await demo.tickets()).value, []);
  assert.equal((await demo.createTicket({ locationId: 'loc_1', title: 'x', date: '2026-10-18', startTime: '13:00', endTime: '17:00', priceCents: 4500, quantity: 1 })).status, 409);
});

test('an item read at the door keeps its guest, the bookings that read, and a member\'s visits', () => {
  const band = { id: 'band_1', serial: 'BYT424-0301', state: 'active', tier: 'platinum', holder: 'Ama', linkedAt: '2026-10-18T17:00:00.000Z' };
  const read = reviveBandAtDoor({
    band,
    bookings: [
      { id: 'ord_1', kind: 'ticket', startsAt: '2026-10-18T17:00:00.000Z', pass: 'ISSUED' },
      { id: 'off_1', startsAt: 'soon' },
      { id: 'off_2', kind: 'booking', startsAt: '2026-10-18T19:00:00.000Z', pass: 'ISSUED' },
    ],
  });
  assert.equal(read?.band.holder, 'Ama');
  assert.equal(read?.band.linkedAt?.toISOString(), '2026-10-18T17:00:00.000Z');
  assert.deepEqual(read?.bookings.map((row) => row.kind), ['ticket', 'booking']);
  assert.equal(read?.member, undefined);
  assert.equal(reviveBandAtDoor({ band: { ...band, holder: '' } })?.band.holder, undefined);
  assert.deepEqual(reviveBandAtDoor({ band, bookings: 'nope' })?.bookings, []);
  assert.equal(reviveBandAtDoor({ band: { id: 'band_1', serial: 'table 4' } }), undefined);
  const fob = reviveBandAtDoor({ band: { ...band, form: 'key_fob' }, bookings: [], member: { visits: 7.6, lastVisitAt: '2026-10-11T22:00:00.000Z' } });
  assert.deepEqual(fob?.member, { visits: 7, lastVisitAt: new Date('2026-10-11T22:00:00.000Z') });
  assert.equal(reviveBandAtDoor({ band, bookings: [], member: { visits: 'many' } })?.member, undefined);
});

test('an item is read, linked and its member\'s visit logged through the pass routes', async () => {
  const band = { id: 'band_1', serial: 'BYT424-0301', state: 'active', holder: 'Ama' };
  const { authorized, calls } = stubFetch(() => ({ status: 200, body: { band, member: { visits: 3 }, alreadyLogged: true } }));
  const api = httpConsoleTransport(authorized);
  assert.equal((await api.readBand(' https://bytspot.app/BYT424-0301 ')).value?.band.serial, 'BYT424-0301');
  assert.equal((await api.linkBand('BYT424-0301', 'ord_1')).value?.holder, 'Ama');
  assert.deepEqual((await api.logVisit(' BYT424-0301 ')).value, { member: { visits: 3, lastVisitAt: undefined }, alreadyLogged: true });
  assert.deepEqual(
    calls.map((call) => call.path),
    ['/vendor/passes/band', '/vendor/passes/band/link', '/vendor/passes/band/visit'],
  );
  assert.deepEqual(JSON.parse(String(calls[0].init?.body)), { band: 'https://bytspot.app/BYT424-0301' });
  assert.deepEqual(JSON.parse(String(calls[1].init?.body)), { band: 'BYT424-0301', bookingId: 'ord_1' });
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), { band: 'BYT424-0301' });

  const demo = demoConsoleTransport();
  assert.equal((await demo.readBand('BYT424-0301')).status, 404);
  assert.equal((await demo.linkBand('BYT424-0301', 'ord_1')).status, 404);
  assert.equal((await demo.logVisit('BYT424-0301')).status, 404);
});

const activityRow = {
  id: 'act_1', locationId: 'loc_1', place: 'Bar One', kind: 'dj', title: 'DJ Kay', details: null, date: '2027-01-15', startTime: '22:00', endTime: '02:00',
  startsAt: '2027-01-16T03:00:00.000Z', endsAt: '2027-01-16T07:00:00.000Z', timezone: 'America/New_York', repeatsUntil: null, action: 'none', actionUrl: null,
  photoUrl: 'https://api.bytspot.app/media/promo/ph1', state: 'rejected', reviewNote: 'Blurry', sellerId: 'sel_1',
};

test('an activity keeps only what the console shows, and one it can\'t read is dropped', () => {
  const activity = reviveActivity(activityRow);
  assert.equal(activity?.reviewNote, 'Blurry');
  assert.equal(activity?.repeatsUntil, undefined);
  assert.equal(activity && 'sellerId' in activity, false);
  assert.equal(reviveActivity({ ...activityRow, state: 'something_new' })?.state, 'pending', 'an unknown state never reads as approved');
  assert.equal(reviveActivity({ ...activityRow, photoUrl: 'javascript:alert(1)' })?.photoUrl, undefined);
  assert.deepEqual(
    reviveActivities({ activities: [activityRow, { ...activityRow, startsAt: 'soon' }], places: [{ id: 'loc_1', name: 'Bar One' }, { name: 'No id' }] }),
    { activities: [activity], places: [{ id: 'loc_1', name: 'Bar One' }] },
  );
});

test('activities go to their API paths, with a photo only when one was picked', async () => {
  const { authorized, calls } = stubFetch((path) => ({ status: 200, body: path.endsWith('/remove') ? { removed: true } : { activity: activityRow, activities: [activityRow], places: [] } }));
  const api = httpConsoleTransport(authorized);
  const draft: ActivityDraft = {
    locationId: 'loc_1', kind: 'dj', title: ' DJ Kay ', details: ' ', date: '2027-01-15', startTime: '22:00', endTime: '02:00', repeats: true, action: 'none', actionUrl: 'https://left.over',
  };
  assert.equal((await api.activities()).value?.activities.length, 1);
  assert.equal((await api.createActivity({ ...draft, photo: 'data:image/jpeg;base64,AAAA' })).value?.id, 'act_1');
  assert.equal((await api.editActivity('act 1', { ...draft, action: 'tickets', actionUrl: ' https://tix.example/1 ' })).value?.id, 'act_1');
  assert.equal((await api.removeActivity('act_1')).value, true);
  assert.deepEqual(calls.map((call) => call.path), ['/vendor/activities', '/vendor/activities', '/vendor/activities/act%201', '/vendor/activities/act_1/remove']);
  const sent = { locationId: 'loc_1', kind: 'dj', title: 'DJ Kay', date: '2027-01-15', startTime: '22:00', endTime: '02:00', repeats: true, action: 'none' };
  assert.deepEqual(JSON.parse(String(calls[1].init?.body)), { ...sent, photo: 'data:image/jpeg;base64,AAAA' });
  assert.deepEqual(JSON.parse(String(calls[2].init?.body)), { ...sent, action: 'tickets', actionUrl: 'https://tix.example/1' });
});

test('an activity needs a place, a name, a time and, the first time, a photo', () => {
  const draft: ActivityDraft = { locationId: 'loc_1', kind: 'dj', title: 'DJ Kay', details: '', date: '2027-01-15', startTime: '22:00', endTime: '02:00', repeats: false, action: 'none', actionUrl: '' };
  assert.deepEqual(activityDraftProblems(draft, true), ['Add a photo']);
  assert.deepEqual(activityDraftProblems(draft, false), []);
  assert.deepEqual(activityDraftProblems({ ...draft, action: 'rsvp', actionUrl: 'bar.example' }, false), ['Paste the full https link the button opens']);
  assert.equal(activityDraftProblems({ ...draft, locationId: '', title: ' ', date: '', startTime: '' }, true).length, 5);
});
