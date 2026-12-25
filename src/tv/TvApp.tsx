import { QRCodeSVG } from 'qrcode.react';
import { useCallback, useEffect, useRef, useState } from 'react';
import { promoKindLabel, promoWhen } from '../promo/promoText.ts';
import { trpc } from '../utils/trpc';
import {
  PAIRING_SYNC_MS, PLAYS_PER_SYNC, promoLink, queuePlay, slideAfter, SLIDE_MS, slidesFor, SYNC_MS, withoutSent,
  type TvPlay, type TvPromo, type TvSlide,
} from './tvLoop.ts';
import './tv.css';

const TOKEN_KEY = 'bytspot_tv_token';
const PLAYLIST_KEY = 'bytspot_tv_playlist';
const PLAYS_KEY = 'bytspot_tv_plays';
/** A TV left on picks up a new version of this page twice a day. */
const RELOAD_AFTER_MS = 12 * 60 * 60 * 1000;

type Playlist = { venueName: string; promos: TvPromo[] };
type Reply = { state: 'unknown' } | { state: 'waiting'; code: string } | ({ state: 'playing' } & Playlist);

function read<T>(key: string, fallback: T): T {
  try {
    const raw = localStorage.getItem(key);
    return raw ? (JSON.parse(raw) as T) : fallback;
  } catch { return fallback; }
}
function write(key: string, value: unknown): void {
  try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* Storage is full or off: keep playing from memory. */ }
}

/** Bytspot TV: shows a pairing code, then plays one venue's promos. */
export default function TvApp() {
  const token = useRef<string | null>(read<string | null>(TOKEN_KEY, null));
  const plays = useRef<TvPlay[]>(read<TvPlay[]>(PLAYS_KEY, []));
  const openedAt = useRef(Date.now());
  const [code, setCode] = useState<string | null>(null);
  const [playlist, setPlaylist] = useState<Playlist | null>(() => (read<string | null>(TOKEN_KEY, null) ? read<Playlist | null>(PLAYLIST_KEY, null) : null));
  const [offline, setOffline] = useState(false);

  const keepPlays = useCallback((next: TvPlay[]) => { plays.current = next; write(PLAYS_KEY, next); }, []);

  useEffect(() => {
    let stopped = false;
    let timer: ReturnType<typeof setTimeout>;
    const forget = () => {
      token.current = null;
      keepPlays([]);
      write(TOKEN_KEY, null);
      write(PLAYLIST_KEY, null);
      setPlaylist(null);
      setCode(null);
    };
    const tick = async () => {
      let next = PAIRING_SYNC_MS;
      try {
        if (!token.current) {
          const started: { token: string; code: string } = await trpc.tv.start.mutate();
          if (stopped) return;
          token.current = started.token;
          write(TOKEN_KEY, started.token);
          setCode(started.code);
        } else {
          const sent = plays.current.slice(0, PLAYS_PER_SYNC);
          const reply: Reply = await trpc.tv.sync.mutate({ token: token.current, plays: sent });
          if (stopped) return;
          if (reply.state === 'unknown') {
            forget();
            next = 1_000;
          } else if (reply.state === 'waiting') {
            setCode(reply.code);
          } else {
            keepPlays(withoutSent(plays.current, sent));
            const list = { venueName: reply.venueName, promos: reply.promos };
            write(PLAYLIST_KEY, list);
            setPlaylist(list);
            setCode(null);
            next = plays.current.length >= PLAYS_PER_SYNC ? PAIRING_SYNC_MS : SYNC_MS;
            if (Date.now() - openedAt.current > RELOAD_AFTER_MS) { window.location.reload(); return; }
          }
        }
        setOffline(false);
      } catch {
        // Keep playing what it has. Promos still drop out as they end.
        if (stopped) return;
        setOffline(true);
        next = token.current ? SYNC_MS : PAIRING_SYNC_MS;
      }
      timer = setTimeout(tick, next);
    };
    void tick();
    return () => { stopped = true; clearTimeout(timer); };
  }, [keepPlays]);

  useEffect(() => {
    type Lock = { request: (type: 'screen') => Promise<unknown> };
    const wake = (navigator as unknown as { wakeLock?: Lock }).wakeLock;
    const hold = () => { if (document.visibilityState === 'visible') wake?.request('screen').catch(() => undefined); };
    hold();
    document.addEventListener('visibilitychange', hold);
    return () => document.removeEventListener('visibilitychange', hold);
  }, []);

  const onPlayed = useCallback((promoId: string, startedAt: string) => {
    keepPlays(queuePlay(plays.current, { playId: crypto.randomUUID(), promoId, startedAt, durationMs: SLIDE_MS }));
  }, [keepPlays]);

  if (playlist) return <Player playlist={playlist} onPlayed={onPlayed} />;
  return (
    <main className="tv tv-center">
      <p className="tv-brand">Bytspot TV</p>
      {code ? (
        <>
          <h1 className="tv-code" aria-label={code.split('').join(' ')}>{code}</h1>
          <p className="tv-text">Type this code in Bytspot Admin, under Bytspot TV.</p>
        </>
      ) : <p className="tv-text">{offline ? "Can't reach Bytspot. Check this TV's internet." : 'Getting a code…'}</p>}
    </main>
  );
}

function Player({ playlist, onPlayed }: { playlist: Playlist; onPlayed: (promoId: string, startedAt: string) => void }) {
  const latest = useRef(playlist);
  useEffect(() => { latest.current = playlist; }, [playlist]);
  const [turn, setTurn] = useState<{ slide: TvSlide; count: number }>(() => ({ slide: slideAfter(slidesFor(playlist.promos, new Date()), null), count: 0 }));

  useEffect(() => {
    const startedAt = new Date();
    let hidden = document.visibilityState !== 'visible';
    const watch = () => { hidden ||= document.visibilityState !== 'visible'; };
    document.addEventListener('visibilitychange', watch);
    const timer = setTimeout(() => {
      // Only a promo on screen for its whole time counts as played.
      if (turn.slide.type === 'promo' && !hidden) onPlayed(turn.slide.promo.id, startedAt.toISOString());
      setTurn({ slide: slideAfter(slidesFor(latest.current.promos, new Date()), turn.slide.key), count: turn.count + 1 });
    }, SLIDE_MS);
    return () => { clearTimeout(timer); document.removeEventListener('visibilitychange', watch); };
  }, [turn, onPlayed]);

  const { slide } = turn;
  const now = new Date();
  const shownPhoto = slide.type === 'promo' ? slide.promo.photoUrl : null;
  const photos = [...new Set([...playlist.promos.map((promo) => promo.photoUrl), shownPhoto])].filter((url): url is string => Boolean(url));
  return (
    <main className="tv">
      {/* Every photo stays loaded, so the loop keeps its pictures when the internet drops. */}
      {photos.map((url) => (
        <img key={url} src={url} alt="" className="tv-photo" style={{ opacity: url === shownPhoto ? 1 : 0 }}
          onError={(e) => { e.currentTarget.style.visibility = 'hidden'; }} />
      ))}
      <div className="tv-shade" />
      <div className="tv-slide" key={turn.count}>
        <p className="tv-brand">{playlist.venueName}</p>
        {slide.type === 'promo' ? (
          <div className="tv-row">
            <div className="tv-words">
              <p className="tv-kind">{promoKindLabel(slide.promo.kind)}</p>
              <h1 className="tv-title">{slide.promo.title}</h1>
              <p className="tv-when">{promoWhen(slide.promo, now)}</p>
              {slide.promo.details && <p className="tv-text">{slide.promo.details}</p>}
            </div>
            <Code value={promoLink(slide.promo.id)} label={slide.promo.actionLabel ? `Scan: ${slide.promo.actionLabel}` : 'Scan for details'} />
          </div>
        ) : slide.type === 'coming-up' ? (
          <div className="tv-words">
            <h1 className="tv-title">Coming up here</h1>
            <ul className="tv-list">
              {slide.promos.map((promo) => <li key={promo.id}><strong>{promo.title}</strong><span>{promoWhen(promo, now)}</span></li>)}
            </ul>
          </div>
        ) : (
          <div className="tv-row">
            <div className="tv-words">
              <h1 className="tv-title">Plan the rest of your night</h1>
              <p className="tv-text">Find spots, make a plan and send it to friends. Free on iPhone.</p>
            </div>
            <Code value="https://apps.apple.com/app/id6761876421" label="Scan to get Bytspot" />
          </div>
        )}
      </div>
    </main>
  );
}

function Code({ value, label }: { value: string; label: string }) {
  return (
    <div className="tv-code-card">
      <QRCodeSVG value={value} level="M" marginSize={2} className="tv-qr" title={label} />
      <p>{label}</p>
    </div>
  );
}
