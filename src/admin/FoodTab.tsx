import { useCallback, useEffect, useState } from 'react';
import { trpc } from '../utils/trpc';
import { foodSave, foodsText, ORDER_DAYS, type FoodDraft, type FoodItem } from './foodForm.ts';

type Culture = { id: string; name: string; active: boolean };
type Status = 'draft' | 'paused' | 'live' | 'needs_confirming' | 'culture_hidden';
type Listing = {
  id: string; name: string; cultureId: string; cultureName: string; kind: 'home' | 'licensed'; items: FoodItem[];
  orderDays: number[]; noticeHours: number; area: string; phone: string; permitNumber: string | null; status: Status;
  confirmedAt: string | null; photoUrl: string | null; calls: { total: number; last30: number };
};
type Tools = { sendPhoto: (listingId: string, file: File) => Promise<void>; errorText: (err: unknown) => string };

const STATUS: Record<Status, string> = {
  live: 'Live', draft: 'Needs approval', paused: 'Paused', needs_confirming: 'Hidden: confirm with seller', culture_hidden: 'Hidden: culture is off',
};
const EMPTY: FoodDraft = {
  name: '', cultureId: '', kind: 'home', foods: '', orderDays: [], noticeHours: '24', area: '', phone: '', permitNumber: '',
};
const input = 'admin-input';

/** Taste of home: cultural food sellers guests call to order from. */
export function FoodTab({ sendPhoto, errorText }: Tools) {
  const [cultures, setCultures] = useState<Culture[]>([]);
  const [listings, setListings] = useState<Listing[] | null>(null);
  const [draft, setDraft] = useState<FoodDraft | null>(null);
  const [checked, setChecked] = useState<Record<string, boolean>>({});
  const [newCulture, setNewCulture] = useState('');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      const result = await trpc.admin.food.list.query();
      setCultures(result.cultures);
      setListings(result.listings);
    } catch (err) {
      setError(errorText(err));
      setListings((now) => now ?? []);
    }
  }, [errorText]);
  useEffect(() => { void load(); }, [load]);

  const run = async (work: () => Promise<string | null>) => {
    setBusy(true); setError(null); setNote(null);
    try {
      setNote(await work());
      await load();
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  const save = () => {
    if (!draft) return;
    const result = foodSave(draft);
    if ('problem' in result) { setError(result.problem); return; }
    void run(async () => {
      const saved = await trpc.admin.food.save.mutate(result.value);
      setDraft(null);
      setChecked((all) => ({ ...all, [saved.id]: false }));
      return saved.needsApproval ? 'Saved. Guests see it once you approve it.' : 'Saved.';
    });
  };

  const addCulture = () => run(async () => {
    await trpc.admin.food.saveCulture.mutate({ name: newCulture.trim() });
    setNewCulture('');
    return 'Culture added. Guests see it once it has a live seller.';
  });

  const edit = (row: Listing) => {
    setError(null); setNote(null);
    setDraft({
      id: row.id, name: row.name, cultureId: row.cultureId, kind: row.kind, foods: foodsText(row.items), orderDays: row.orderDays,
      noticeHours: String(row.noticeHours), area: row.area, phone: row.phone, permitNumber: row.permitNumber ?? '',
    });
  };

  return (
    <div className="admin-stack">
      <section className="admin-card">
        <div className="admin-stack">
          <p className="admin-strong">Taste of home</p>
          <p className="admin-small">Guests tap Call to order, then pay and pick up from the seller. Call taps are counted; orders are not. A seller you haven't confirmed for 14 days is hidden.</p>
          <div className="admin-inline">
            <button type="button" className="admin-button primary" disabled={busy} onClick={() => { setError(null); setNote(null); setDraft(EMPTY); }}>Add a seller</button>
          </div>
          {note && <p className="admin-small" role="status">{note}</p>}
          {error && !draft && <p className="admin-warn" role="alert">{error}</p>}
        </div>
      </section>

      {draft && (
        <section className="admin-card">
          <form className="admin-stack" onSubmit={(e) => { e.preventDefault(); save(); }}>
            <p className="admin-strong">{draft.id ? `Edit ${draft.name || 'seller'}` : 'New seller'}</p>
            <input className={input} placeholder="Seller name" aria-label="Seller name" maxLength={80} value={draft.name} onChange={(e) => setDraft({ ...draft, name: e.target.value })} />
            <select className="admin-select" aria-label="Culture" value={draft.cultureId} onChange={(e) => setDraft({ ...draft, cultureId: e.target.value })}>
              <option value="">Pick a culture</option>
              {cultures.map((c) => <option key={c.id} value={c.id}>{c.name}{c.active ? '' : ' (off)'}</option>)}
            </select>
            <select className="admin-select" aria-label="Kitchen" value={draft.kind} onChange={(e) => setDraft({ ...draft, kind: e.target.value as FoodDraft['kind'] })}>
              <option value="home">Home kitchen: food that keeps without refrigeration</option>
              <option value="licensed">Licensed kitchen, caterer, restaurant or truck</option>
            </select>
            {draft.kind === 'licensed' && (
              <input className={input} placeholder="Permit number" aria-label="Permit number" maxLength={60} value={draft.permitNumber} onChange={(e) => setDraft({ ...draft, permitNumber: e.target.value })} />
            )}
            <textarea className={input} rows={5} aria-label="Foods" placeholder={'One food per line, with its starting price\nChin chin, 8\nCoconut bread, 12'} value={draft.foods} onChange={(e) => setDraft({ ...draft, foods: e.target.value })} />
            <div className="admin-inline" role="group" aria-label="Order days">
              {ORDER_DAYS.map(([day, label]) => (
                <label key={day} className="admin-check">
                  <input type="checkbox" checked={draft.orderDays.includes(day)}
                    onChange={(e) => setDraft({ ...draft, orderDays: e.target.checked ? [...draft.orderDays, day] : draft.orderDays.filter((d) => d !== day) })} />
                  {label}
                </label>
              ))}
            </div>
            <label className="admin-small">Notice needed, in hours
              <input className={input} inputMode="numeric" value={draft.noticeHours} onChange={(e) => setDraft({ ...draft, noticeHours: e.target.value })} />
            </label>
            <input className={input} placeholder="Neighborhood, e.g. West End, Atlanta" aria-label="Neighborhood" maxLength={60} value={draft.area} onChange={(e) => setDraft({ ...draft, area: e.target.value })} />
            <input className={input} type="tel" placeholder="Phone for orders" aria-label="Phone for orders" maxLength={40} value={draft.phone} onChange={(e) => setDraft({ ...draft, phone: e.target.value })} />
            {error && <p className="admin-warn" role="alert">{error}</p>}
            <div className="admin-inline">
              <button type="submit" className="admin-button primary" disabled={busy}>Save</button>
              <button type="button" className="admin-button" disabled={busy} onClick={() => { setDraft(null); setError(null); }}>Cancel</button>
            </div>
          </form>
        </section>
      )}

      {listings === null ? <p className="admin-muted">Loading…</p> : listings.length === 0 ? <p className="admin-muted">No sellers yet.</p> : listings.map((row) => (
        <section key={row.id} className="admin-card">
          <div className="admin-stack">
            {row.photoUrl && <img src={row.photoUrl} alt="" style={{ width: 140, height: 100, objectFit: 'cover', borderRadius: 8 }} />}
            <p className="admin-strong">{row.name}<span className="admin-tag">{STATUS[row.status]}</span></p>
            <p className="admin-small">{row.cultureName} · {row.area} · {row.phone}{row.permitNumber ? ` · Permit ${row.permitNumber}` : ''}</p>
            <p className="admin-small">{row.items.map((item) => item.name).join(', ')}</p>
            <p className="admin-small">Call taps: {row.calls.last30} in 30 days, {row.calls.total} in all{row.confirmedAt ? ` · Confirmed ${new Date(row.confirmedAt).toLocaleDateString()}` : ''}</p>
            {(row.status === 'draft' || row.status === 'paused') && (
              <label className="admin-check">
                <input type="checkbox" checked={checked[row.id] ?? false} onChange={(e) => setChecked({ ...checked, [row.id]: e.target.checked })} />
                {row.kind === 'licensed' ? 'I checked this permit is valid.' : 'I checked that every food here keeps without refrigeration.'}
              </label>
            )}
            <div className="admin-inline">
              {row.status === 'draft' || row.status === 'paused' ? (
                <button type="button" className="admin-button primary" disabled={busy || !checked[row.id]}
                  onClick={() => run(async () => { await trpc.admin.food.approve.mutate({ listingId: row.id, checked: true }); return `${row.name} is approved.`; })}>Approve</button>
              ) : (
                <>
                  <button type="button" className="admin-button" disabled={busy}
                    onClick={() => run(async () => { await trpc.admin.food.confirm.mutate({ listingId: row.id }); return `${row.name} is confirmed for 14 days.`; })}>Seller confirmed</button>
                  <button type="button" className="admin-button" disabled={busy}
                    onClick={() => run(async () => { await trpc.admin.food.pause.mutate({ listingId: row.id }); return `${row.name} is paused.`; })}>Pause</button>
                </>
              )}
              <button type="button" className="admin-button" disabled={busy} onClick={() => edit(row)}>Edit</button>
              <label className="admin-inline">
                <input type="file" accept="image/jpeg,image/png,image/webp" disabled={busy} style={{ display: 'none' }}
                  onChange={(e) => {
                    const file = e.target.files?.[0];
                    e.target.value = '';
                    if (file) void run(async () => { await sendPhoto(row.id, file); return 'Photo saved.'; });
                  }} />
                <span className="admin-tag" style={{ cursor: 'pointer' }}>{row.photoUrl ? 'Replace photo' : 'Add photo'}</span>
              </label>
            </div>
          </div>
        </section>
      ))}

      <section className="admin-card">
        <div className="admin-stack">
          <p className="admin-strong">Cultures</p>
          <p className="admin-small">Turning one off hides its sellers.</p>
          {cultures.map((c) => (
            <label key={c.id} className="admin-check">
              <input type="checkbox" checked={c.active} disabled={busy}
                onChange={(e) => { const active = e.target.checked; void run(async () => { await trpc.admin.food.saveCulture.mutate({ id: c.id, name: c.name, active }); return null; }); }} />
              {c.name}
            </label>
          ))}
          <div className="admin-inline">
            <input className={input} placeholder="Add a culture, e.g. Haitian" aria-label="Add a culture" maxLength={40} value={newCulture} onChange={(e) => setNewCulture(e.target.value)} />
            <button type="button" className="admin-button" disabled={busy || newCulture.trim().length < 2} onClick={addCulture}>Add</button>
          </div>
        </div>
      </section>
    </div>
  );
}
