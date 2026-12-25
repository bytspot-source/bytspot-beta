import { useEffect, useState } from 'react';
import { trpc } from '../utils/trpc';
import { useDebounced } from './ListControls.tsx';

export type PickedVenue = { id: string; name: string; address: string; takesTables: boolean };

/** Finds a listed place by name. */
export function VenuePicker({ onPick }: { onPick: (venue: PickedVenue) => void }) {
  const [text, setText] = useState('');
  const [found, setFound] = useState<PickedVenue[] | null>(null);
  const [failed, setFailed] = useState(false);
  const query = useDebounced(text.trim());

  useEffect(() => {
    setFailed(false);
    if (query.length < 2) { setFound(null); return; }
    let stale = false;
    trpc.admin.promos.venues.query({ query })
      .then((result: { venues: PickedVenue[] }) => { if (!stale) setFound(result.venues); })
      .catch(() => { if (!stale) { setFound(null); setFailed(true); } });
    return () => { stale = true; };
  }, [query]);

  return (
    <div className="admin-stack">
      <input className="admin-input" placeholder="Find the bar or restaurant" aria-label="Find the bar or restaurant" value={text} onChange={(e) => setText(e.target.value)} />
      {failed && <p className="admin-warn">Couldn't search places. Try again.</p>}
      {found?.length === 0 && <p className="admin-small">No listed place has that name. Add it in Places first.</p>}
      {found?.map((venue) => (
        <button key={venue.id} type="button" className="admin-button" onClick={() => { onPick(venue); setText(''); setFound(null); }}>
          {venue.name} · {venue.address}
        </button>
      ))}
    </div>
  );
}
