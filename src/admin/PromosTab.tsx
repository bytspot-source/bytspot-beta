import { useCallback, useEffect, useState } from 'react';
import { PROMO_KIND_LABELS, promoKindLabel } from '../promo/promoText.ts';
import { trpc } from '../utils/trpc';
import { localInput, promoSave, PROMO_ACTION_LABELS, type PromoAction, type PromoDraft } from './promoForm.ts';
import { VenuePicker } from './VenuePicker.tsx';

type Promo = {
  id: string; venueId: string; venueName: string; venueHidden: boolean; kind: string; title: string; details: string | null;
  startsAt: string; endsAt: string; action: PromoAction; actionUrl: string | null; state: 'draft' | 'live' | 'paused' | 'ended';
  photoUrl: string | null;
  numbers: { views: number; opens: number; scans: number; actions: number; checkIns: number; plays: number };
};
type Tools = { sendPhoto: (promoId: string, file: File) => Promise<void>; errorText: (err: unknown) => string };

const STATE: Record<Promo['state'], string> = { draft: 'Draft', live: 'Live', paused: 'Paused', ended: 'Ended' };
const EMPTY: PromoDraft = { venueId: '', venueName: '', kind: 'dj', title: '', details: '', starts: '', ends: '', action: 'none', actionUrl: '' };
const input = 'admin-input';
const when = (iso: string) => new Date(iso).toLocaleString([], { weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });

/** Bar and restaurant promos for Home, the Map and Bytspot TV. */
export function PromosTab({ sendPhoto, errorText }: Tools) {
  const [promos, setPromos] = useState<Promo[] | null>(null);
  const [draft, setDraft] = useState<PromoDraft | null>(null);
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setPromos((await trpc.admin.promos.list.query()).promos);
    } catch (err) {
      setError(errorText(err));
      setPromos((now) => now ?? []);
    }
  }, [errorText]);
  useEffect(() => { void load(); }, [load]);

  const run = async (work: () => Promise<string>) => {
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
  const open = (next: PromoDraft) => { setError(null); setNote(null); setDraft(next); };
  const save = () => {
    if (!draft) return;
    const result = promoSave(draft, new Date());
    if ('problem' in result) { setError(result.problem); return; }
    void run(async () => {
      await trpc.admin.promos.save.mutate(result.value);
      setDraft(null);
      return draft.id ? 'Saved.' : 'Saved as a draft. Add a photo, then make it live.';
    });
  };

  return (
    <div className="admin-stack">
      <section className="admin-card">
        <div className="admin-stack">
          <p className="admin-strong">Promos</p>
          <p className="admin-small">Guests see a live promo on Home and the Map on the day, until it ends. Leave out drink prices and discounts. Check-ins show who came while it ran, not that the promo brought them.</p>
          <div className="admin-inline"><button type="button" className="admin-button primary" disabled={busy} onClick={() => open(EMPTY)}>Add a promo</button></div>
          {note && <p className="admin-small" role="status">{note}</p>}
          {error && !draft && <p className="admin-warn" role="alert">{error}</p>}
        </div>
      </section>

      {draft && (
        <section className="admin-card">
          <form className="admin-stack" onSubmit={(e) => { e.preventDefault(); save(); }}>
            <p className="admin-strong">{draft.id ? 'Edit promo' : 'New promo'}</p>
            {draft.venueId ? (
              <div className="admin-inline">
                <span className="admin-strong">{draft.venueName}</span>
                <button type="button" className="admin-button" onClick={() => setDraft({ ...draft, venueId: '', venueName: '' })}>Change place</button>
              </div>
            ) : (
              <VenuePicker onPick={(venue) => setDraft({ ...draft, venueId: venue.id, venueName: venue.name })} />
            )}
            <select className="admin-select" aria-label="Type" value={draft.kind} onChange={(e) => setDraft({ ...draft, kind: e.target.value })}>
              {Object.entries(PROMO_KIND_LABELS).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
            </select>
            <input className={input} placeholder="Title, e.g. DJ Kay all night" aria-label="Title" maxLength={60} value={draft.title} onChange={(e) => setDraft({ ...draft, title: e.target.value })} />
            <textarea className={input} rows={3} placeholder="Details (optional)" aria-label="Details" maxLength={240} value={draft.details} onChange={(e) => setDraft({ ...draft, details: e.target.value })} />
            <label className="admin-small">Starts (this computer's time)
              <input className={input} type="datetime-local" value={draft.starts} onChange={(e) => setDraft({ ...draft, starts: e.target.value })} />
            </label>
            <label className="admin-small">Ends
              <input className={input} type="datetime-local" value={draft.ends} onChange={(e) => setDraft({ ...draft, ends: e.target.value })} />
            </label>
            <select className="admin-select" aria-label="Button" value={draft.action} onChange={(e) => setDraft({ ...draft, action: e.target.value as PromoAction })}>
              {Object.entries(PROMO_ACTION_LABELS).map(([id, label]) => <option key={id} value={id}>{id === 'table' ? `${label} (uses the place's booking link)` : label}</option>)}
            </select>
            {(draft.action === 'rsvp' || draft.action === 'tickets') && (
              <input className={input} type="url" placeholder="https:// link the button opens" aria-label="Button link" maxLength={500} value={draft.actionUrl} onChange={(e) => setDraft({ ...draft, actionUrl: e.target.value })} />
            )}
            {error && <p className="admin-warn" role="alert">{error}</p>}
            <div className="admin-inline">
              <button type="submit" className="admin-button primary" disabled={busy}>Save</button>
              <button type="button" className="admin-button" disabled={busy} onClick={() => { setDraft(null); setError(null); }}>Cancel</button>
            </div>
          </form>
        </section>
      )}

      {promos === null ? <p className="admin-muted">Loading…</p> : promos.length === 0 ? <p className="admin-muted">No promos yet.</p> : promos.map((promo) => (
        <section key={promo.id} className="admin-card">
          <div className="admin-stack">
            {promo.photoUrl && <img src={promo.photoUrl} alt="" style={{ width: 140, height: 100, objectFit: 'cover', borderRadius: 8 }} />}
            <p className="admin-strong">{promo.title}<span className="admin-tag">{STATE[promo.state]}</span></p>
            <p className="admin-small">{promo.venueName} · {promoKindLabel(promo.kind)} · {when(promo.startsAt)} to {when(promo.endsAt)} · {PROMO_ACTION_LABELS[promo.action]}</p>
            {promo.venueHidden && <p className="admin-warn">This place is hidden, so guests don't see its promos.</p>}
            <p className="admin-small">Seen on Home {promo.numbers.views} · Opened {promo.numbers.opens} · Button taps {promo.numbers.actions} · Checked in while it ran {promo.numbers.checkIns}</p>
            <p className="admin-small">On TV: played {promo.numbers.plays} · Scanned {promo.numbers.scans}</p>
            {promo.state !== 'ended' && (
              <div className="admin-inline">
                <button type="button" className={`admin-button ${promo.state === 'live' ? '' : 'primary'}`} disabled={busy}
                  onClick={() => run(async () => {
                    const live = promo.state !== 'live';
                    await trpc.admin.promos.setLive.mutate({ promoId: promo.id, live });
                    return `${promo.title} is ${live ? 'live' : 'paused'}.`;
                  })}>{promo.state === 'live' ? 'Pause' : 'Make live'}</button>
                <button type="button" className="admin-button" disabled={busy} onClick={() => open({
                  id: promo.id, venueId: promo.venueId, venueName: promo.venueName, kind: promo.kind, title: promo.title, details: promo.details ?? '',
                  starts: localInput(promo.startsAt), ends: localInput(promo.endsAt), action: promo.action, actionUrl: promo.actionUrl ?? '',
                })}>Edit</button>
                <label className="admin-inline">
                  <input type="file" accept="image/jpeg,image/png,image/webp" disabled={busy} style={{ display: 'none' }}
                    onChange={(e) => {
                      const file = e.target.files?.[0];
                      e.target.value = '';
                      if (file) void run(async () => { await sendPhoto(promo.id, file); return 'Photo saved.'; });
                    }} />
                  <span className="admin-tag" style={{ cursor: 'pointer' }}>{promo.photoUrl ? 'Replace photo' : 'Add photo'}</span>
                </label>
              </div>
            )}
            {promo.state === 'ended' && (
              <div className="admin-inline">
                <button type="button" className="admin-button" disabled={busy}
                  onClick={() => {
                    if (!window.confirm(`Remove ${promo.title} at ${promo.venueName}? Its numbers leave this list too.`)) return;
                    void run(async () => { await trpc.admin.promos.remove.mutate({ promoId: promo.id }); return `${promo.title} is removed.`; });
                  }}>Remove</button>
              </div>
            )}
          </div>
        </section>
      ))}
    </div>
  );
}
