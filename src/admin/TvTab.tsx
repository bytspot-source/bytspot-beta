import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { trpc } from '../utils/trpc';
import { VenuePicker, type PickedVenue } from './VenuePicker.tsx';

type Screen = { id: string; label: string | null; venueName: string; online: boolean; lastSeenAt: string | null; plays24h: number };

/** The TVs playing Bytspot, and which venue each one belongs to. */
export function TvTab({ errorText }: { errorText: (err: unknown) => string }) {
  const [screens, setScreens] = useState<Screen[] | null>(null);
  const [venue, setVenue] = useState<PickedVenue | null>(null);
  const [code, setCode] = useState('');
  const [label, setLabel] = useState('Main TV');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setScreens((await trpc.admin.tv.list.query()).screens);
    } catch (err) {
      setError(errorText(err));
      setScreens((now) => now ?? []);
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
  const pair = (event: FormEvent) => {
    event.preventDefault();
    const typed = code.trim().toUpperCase();
    if (!/^[A-Z0-9]{6}$/.test(typed)) { setError('Enter the 6-character code on the TV.'); return; }
    if (!venue) { setError('Pick the place this TV is in.'); return; }
    if (!label.trim()) { setError('Name the TV, like Main bar.'); return; }
    void run(async () => {
      await trpc.admin.tv.pair.mutate({ code: typed, venueId: venue.id, label: label.trim() });
      setCode(''); setVenue(null); setLabel('Main TV');
      return `Paired with ${venue.name}. The TV starts playing within a few seconds.`;
    });
  };

  return (
    <div className="admin-stack">
      <section className="admin-card">
        <form className="admin-stack" onSubmit={pair}>
          <p className="admin-strong">Add a TV</p>
          <p className="admin-small">On the TV, open bytspot.app/screen. It shows a code. The TV plays only its own place's live promos.</p>
          <input className="admin-input" placeholder="Code on the TV" aria-label="Code on the TV" autoCapitalize="characters" autoComplete="off" maxLength={6} value={code} onChange={(e) => setCode(e.target.value)} />
          {venue ? (
            <div className="admin-inline">
              <span className="admin-strong">{venue.name}</span>
              <button type="button" className="admin-button" onClick={() => setVenue(null)}>Change place</button>
            </div>
          ) : <VenuePicker onPick={setVenue} />}
          <input className="admin-input" placeholder="Name, e.g. Main bar" aria-label="TV name" maxLength={40} value={label} onChange={(e) => setLabel(e.target.value)} />
          {note && <p className="admin-small" role="status">{note}</p>}
          {error && <p className="admin-warn" role="alert">{error}</p>}
          <div className="admin-inline"><button type="submit" className="admin-button primary" disabled={busy}>Pair TV</button></div>
        </form>
      </section>
      {screens === null ? <p className="admin-muted">Loading…</p> : screens.length === 0 ? <p className="admin-muted">No TVs yet.</p> : screens.map((screen) => (
        <section key={screen.id} className="admin-card">
          <div className="admin-stack">
            <p className="admin-strong">{screen.venueName} · {screen.label}<span className="admin-tag">{screen.online ? 'Online' : 'Offline'}</span></p>
            <p className="admin-small">Promos played in 24 hours: {screen.plays24h}{screen.online ? '' : ` · Last seen ${screen.lastSeenAt ? new Date(screen.lastSeenAt).toLocaleString() : 'never'}`}</p>
            <div className="admin-inline">
              <button type="button" className="admin-button" disabled={busy}
                onClick={() => { if (window.confirm(`Stop ${screen.label} at ${screen.venueName}?`)) void run(async () => { await trpc.admin.tv.remove.mutate({ screenId: screen.id }); return 'Stopped. The TV goes back to a pairing code.'; }); }}>Remove</button>
            </div>
          </div>
        </section>
      ))}
    </div>
  );
}
