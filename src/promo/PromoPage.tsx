import { useEffect, useState } from 'react';
import { trpc } from '../utils/trpc';
import { promoKindLabel, promoWhen } from './promoText.ts';

type Promo = {
  id: string; kind: string; title: string; details: string | null; startsAt: string; endsAt: string; timeZone: string;
  photoUrl: string | null; action: { kind: string; label: string; url: string } | null;
  venue: { name: string; address: string; lat: number; lng: number };
};

const APP_STORE_URL = 'https://apps.apple.com/app/id6761876421';
const page: React.CSSProperties = { minHeight: '100vh', background: '#050816', color: '#F5F7FB', fontFamily: '-apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif', padding: '24px 20px 40px', boxSizing: 'border-box' };
const card: React.CSSProperties = { maxWidth: 480, margin: '0 auto', display: 'flex', flexDirection: 'column', gap: 16 };
const muted: React.CSSProperties = { color: '#C9D1E3', fontSize: 16, lineHeight: 1.5, margin: 0 };
const button: React.CSSProperties = { display: 'flex', alignItems: 'center', justifyContent: 'center', minHeight: 52, borderRadius: 16, fontSize: 16, fontWeight: 700, textDecoration: 'none' };
const primary: React.CSSProperties = { ...button, background: '#00BFFF', color: '#04111F' };
const secondary: React.CSSProperties = { ...button, border: '1px solid rgba(255,255,255,.22)', color: '#F5F7FB' };

/** One promo, for its link and the QR code on Bytspot TV. Works without the app. */
export function PromoPage({ id, fromTv }: { id: string | null; fromTv: boolean }) {
  const [promo, setPromo] = useState<Promo | null>(null);
  const [state, setState] = useState<'loading' | 'ready' | 'ended' | 'failed'>(id ? 'loading' : 'ended');
  const surface = fromTv ? 'tv' : 'link';

  useEffect(() => {
    if (!id) return;
    let stale = false;
    trpc.promos.get.query({ id }).then((found: Promo) => {
      if (stale) return;
      setPromo(found);
      setState('ready');
      document.title = `${found.title} at ${found.venue.name} · Bytspot`;
      trpc.promos.note.mutate({ events: [{ promoId: id, event: 'open', surface }] }).catch(() => undefined);
    }).catch((err: unknown) => {
      if (!stale) setState((err as { data?: { code?: string } })?.data?.code === 'NOT_FOUND' ? 'ended' : 'failed');
    });
    return () => { stale = true; };
  }, [id, surface]);

  if (state === 'loading') return <main style={page}><p style={{ ...muted, textAlign: 'center' }}>Loading…</p></main>;
  if (!promo) {
    return (
      <main style={page}>
        <div style={card}>
          <h1 style={{ margin: 0, fontSize: 28 }}>{state === 'failed' ? "This page didn't load" : 'This promo has ended'}</h1>
          <p style={muted}>{state === 'failed' ? 'Check your connection and try again.' : "See what's on tonight in the Bytspot app."}</p>
          {state === 'failed'
            ? <a style={primary} href={window.location.href}>Try again</a>
            : <a style={primary} href={APP_STORE_URL}>Get Bytspot on the App Store</a>}
        </div>
      </main>
    );
  }

  const isApple = /iPhone|iPad|iPod/.test(navigator.userAgent);
  const place = encodeURIComponent(`${promo.venue.name}, ${promo.venue.address}`);
  const map = isApple ? `https://maps.apple.com/?q=${place}&ll=${promo.venue.lat},${promo.venue.lng}` : `https://www.google.com/maps/search/?api=1&query=${place}`;
  const noteAction = () => { trpc.promos.note.mutate({ events: [{ promoId: promo.id, event: 'action', surface }] }).catch(() => undefined); };
  return (
    <main style={page}>
      <div style={card}>
        {promo.photoUrl && <img src={promo.photoUrl} alt="" style={{ width: '100%', aspectRatio: '16 / 10', objectFit: 'cover', borderRadius: 24 }} />}
        <p style={{ ...muted, color: '#00BFFF', fontWeight: 700 }}>{promoKindLabel(promo.kind)}</p>
        <h1 style={{ margin: 0, fontSize: 30, lineHeight: 1.15 }}>{promo.title}</h1>
        <p style={{ ...muted, color: '#F5F7FB', fontWeight: 600 }}>{promo.venue.name}<br />{promoWhen(promo, new Date())}</p>
        {promo.details && <p style={muted}>{promo.details}</p>}
        <p style={muted}>{promo.venue.address}</p>
        {promo.action && <a style={primary} href={promo.action.url} rel="noopener noreferrer" onClick={noteAction}>{promo.action.label}</a>}
        <a style={promo.action ? secondary : primary} href={map} rel="noopener noreferrer">Directions</a>
        {isApple && <a style={secondary} href={`bytspot://promo/${encodeURIComponent(promo.id)}`}>Open in Bytspot</a>}
        <a style={{ ...muted, textAlign: 'center' }} href={APP_STORE_URL}>Get Bytspot on the App Store</a>
      </div>
    </main>
  );
}
