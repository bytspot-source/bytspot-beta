import { QRCodeCanvas } from 'qrcode.react';
import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { stayLink } from '../utils/goLinks.ts';
import { trpc } from '../utils/trpc';

type Plate = { id: string; code: string; label: string; area: string; scans: number; taps: number; lastScannedAt: string | null };
type Draft = { id?: string; label: string; area: string; address: string };

const EMPTY: Draft = { label: '', area: '', address: '' };
const input = 'admin-input';

/** The codes printed for guests' stays, and how often each is used. */
export function PlatesTab({ errorText }: { errorText: (err: unknown) => string }) {
  const [plates, setPlates] = useState<Plate[] | null>(null);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setPlates((await trpc.admin.plates.list.query()).plates);
    } catch (err) {
      setError(errorText(err));
      setPlates((now) => now ?? []);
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
  const open = (next: Draft | null) => { setError(null); setNote(null); setDraft(next); };
  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!draft) return;
    const [label, area, address] = [draft.label.trim(), draft.area.trim(), draft.address.trim()];
    if (label.length < 2) { setError('Say where the plate is, like Peachtree Lofts, kitchen.'); return; }
    if (area.length < 2 || /\d/.test(area)) { setError('Enter the neighborhood, like Midtown. Guests see it.'); return; }
    if (!draft.id && !address) { setError('Enter the street address, so distances are right.'); return; }
    void run(async () => {
      const saved: { address: string | null } = await trpc.admin.plates.save.mutate({ ...(draft.id ? { id: draft.id } : {}), label, area, ...(address ? { address } : {}) });
      setDraft(null);
      return saved.address ? `Saved. Distances are from ${saved.address}. If that is wrong, edit the plate before printing.` : 'Saved.';
    });
  };
  const copy = (plate: Plate) => void run(async () => {
    await navigator.clipboard.writeText(stayLink(plate.code));
    return 'Link copied.';
  });
  const download = (plate: Plate) => {
    const canvas = document.getElementById(`plate-${plate.id}`) as HTMLCanvasElement | null;
    if (!canvas) return;
    const link = document.createElement('a');
    link.href = canvas.toDataURL('image/png');
    link.download = `bytspot-stay-${plate.code}.png`;
    link.click();
  };

  return (
    <div className="admin-stack">
      <section className="admin-card">
        <div className="admin-stack">
          <p className="admin-strong">Traveler plates</p>
          <p className="admin-small">A code for a guest's stay. Scanning it shows what's on and places nearby, with no app or sign-in. Guests see the neighborhood, never the address.</p>
          <div className="admin-inline"><button type="button" className="admin-button primary" disabled={busy} onClick={() => open(EMPTY)}>Add a plate</button></div>
          {note && <p className="admin-small" role="status">{note}</p>}
          {error && !draft && <p className="admin-warn" role="alert">{error}</p>}
        </div>
      </section>

      {draft && (
        <section className="admin-card">
          <form className="admin-stack" onSubmit={save}>
            <p className="admin-strong">{draft.id ? 'Edit plate' : 'New plate'}</p>
            <input className={input} placeholder="Where it is, e.g. Peachtree Lofts, kitchen (only your team sees this)" aria-label="Where it is" maxLength={60} value={draft.label} onChange={(e) => setDraft({ ...draft, label: e.target.value })} />
            <input className={input} placeholder="Neighborhood guests see, e.g. Midtown" aria-label="Neighborhood" maxLength={40} value={draft.area} onChange={(e) => setDraft({ ...draft, area: e.target.value })} />
            <input className={input} placeholder={draft.id ? 'New street address, only if it moved' : 'Street address, city and ZIP'} aria-label="Street address" maxLength={300} value={draft.address} onChange={(e) => setDraft({ ...draft, address: e.target.value })} />
            <p className="admin-small">The address only sets distances, to about a block. It isn't kept or shown.</p>
            {error && <p className="admin-warn" role="alert">{error}</p>}
            <div className="admin-inline">
              <button type="submit" className="admin-button primary" disabled={busy}>Save</button>
              <button type="button" className="admin-button" disabled={busy} onClick={() => open(null)}>Cancel</button>
            </div>
          </form>
        </section>
      )}

      {plates === null ? <p className="admin-muted">Loading…</p> : plates.length === 0 ? <p className="admin-muted">No plates yet.</p> : plates.map((plate) => (
        <section key={plate.id} className="admin-card">
          <div className="admin-stack">
            <p className="admin-strong">{plate.label}<span className="admin-tag">{plate.area}</span></p>
            {/* Drawn large so the downloaded file prints sharply. */}
            <QRCodeCanvas id={`plate-${plate.id}`} value={stayLink(plate.code)} size={1024} level="M" marginSize={4} style={{ width: 144, height: 144, borderRadius: 8 }} aria-label={`QR code for ${plate.label}`} />
            <p className="admin-small">{stayLink(plate.code)}</p>
            <p className="admin-small">Scans {plate.scans} · Taps on directions, tickets and booking {plate.taps} · Last scanned {plate.lastScannedAt ? new Date(plate.lastScannedAt).toLocaleString() : 'never'}</p>
            <div className="admin-inline">
              <button type="button" className="admin-button" disabled={busy} onClick={() => download(plate)}>Download QR code</button>
              <button type="button" className="admin-button" disabled={busy} onClick={() => copy(plate)}>Copy link</button>
              <button type="button" className="admin-button" disabled={busy} onClick={() => open({ id: plate.id, label: plate.label, area: plate.area, address: '' })}>Edit</button>
              <button type="button" className="admin-button" disabled={busy}
                onClick={() => { if (window.confirm(`Turn off the code at ${plate.label}? Guests who scan it will see that it isn't in use.`)) void run(async () => { await trpc.admin.plates.remove.mutate({ plateId: plate.id }); return `The code at ${plate.label} is off.`; }); }}>Remove</button>
            </div>
          </div>
        </section>
      ))}
    </div>
  );
}
