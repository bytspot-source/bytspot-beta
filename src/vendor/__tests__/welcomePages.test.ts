import assert from 'node:assert/strict';
import test from 'node:test';
import { httpConsoleTransport } from '../consoleTransport.ts';
import type { AuthorizedFetch } from '../setupTransport.ts';
import { blankWelcomeDraft, reviveWelcomePage, welcomeDraftProblems, wifiCode, wifiProblems } from '../welcomePages.ts';

const draft = blankWelcomeDraft({ id: 'loc_1', label: 'Peach House', phone: '4045550123' });

test('a Wi-Fi code is what a phone camera expects, with special characters escaped', () => {
  assert.equal(wifiCode({ name: 'Peach', password: 'sweetpeach' }), 'WIFI:T:WPA;S:Peach;P:sweetpeach;;');
  assert.equal(wifiCode({ name: 'A;B', password: 'p:a,s"s\\1' }), 'WIFI:T:WPA;S:A\\;B;P:p\\:a\\,s\\"s\\\\1;;');
  assert.equal(wifiCode({ name: 'Open', password: '' }), 'WIFI:T:nopass;S:Open;;');
  assert.equal(wifiCode({ name: ' ', password: 'sweetpeach' }), undefined);
});

test('Wi-Fi details that cannot work are caught before printing', () => {
  assert.deepEqual(wifiProblems({ name: '', password: '' }), []);
  assert.deepEqual(wifiProblems({ name: '', password: 'sweetpeach' }), ['Enter the Wi-Fi name too']);
  assert.equal(wifiProblems({ name: 'Peach', password: 'short' }).length, 1);
  assert.deepEqual(wifiProblems({ name: 'Peach', password: 'sweetpeach' }), []);
});

test('a page starts from the place, needs a name, and drops empty favorites', async () => {
  assert.deepEqual([draft.title, draft.phone, draft.published], ['Peach House', '4045550123', true]);
  assert.deepEqual(welcomeDraftProblems({ ...draft, title: ' ' }), ['Give the page a name']);
  assert.deepEqual(welcomeDraftProblems({ ...draft, favorites: [{ name: '', note: 'Great' }] }), ['Name each favorite place']);
});

test('saving sends only the page, never anything typed for the Wi-Fi code', async () => {
  const sent: { path: string; body: string }[] = [];
  const authorized: AuthorizedFetch = async (path, init) => {
    sent.push({ path, body: String(init?.body) });
    return new Response(JSON.stringify({ page: { ...draft, url: 'https://api.bytspot.app/welcome/ABCD2345', views: 3 } }), { status: 200 });
  };
  const messy = { ...draft, title: ' Peach House ', favorites: [{ name: ' ', note: '' }], wifi: { password: 'sweetpeach' } };
  const result = await httpConsoleTransport(authorized).saveWelcomePage(messy);
  assert.equal(sent[0].path, '/vendor/welcome-pages');
  assert.deepEqual(JSON.parse(sent[0].body), { ...draft, title: 'Peach House', favorites: [] });
  assert.equal(result.value?.views, 3);
});

test('a page with no secure link is not shown as printable', () => {
  assert.equal(reviveWelcomePage({ locationId: 'loc_1', url: 'javascript:alert(1)' }), undefined);
  assert.equal(reviveWelcomePage({ url: 'https://api.bytspot.app/welcome/ABCD2345' }), undefined);
});
