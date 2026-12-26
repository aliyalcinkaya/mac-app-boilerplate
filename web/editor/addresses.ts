/** The scheme of the app's own addresses, such as `notebook:`. Empty when the app has given none. */
let own = '';
export const setOwnScheme = (scheme: string) => void (own = scheme && `${scheme.toLowerCase()}:`);

/** Addresses this page shows and opens. Anything else in a document stays text the person can see. */
export function isLink(address: string): boolean {
  if (!address || /\s/.test(address)) return false;
  try {
    const url = new URL(address);
    if (own && url.protocol === own) return true;
    if (url.protocol === 'mailto:') return /^[^@]+@[^@]+$/.test(url.pathname);
    return (url.protocol === 'https:' || url.protocol === 'http:') && !!url.hostname && !url.username && !url.password;
  } catch {
    return false;
  }
}

/** A file next to the note, or a place in it. Read as a browser reads it, which runs `java<tab>script:` as well. */
export function isFileLink(address: string): boolean {
  try {
    return !!address && new URL(address, 'https://x/').origin === 'https://x';
  } catch {
    return false;
  }
}

/** `example.com` is a web page and `name@example.com` a mail address. Null when it is neither. */
export function completeAddress(typed: string): string | null {
  const text = typed.trim();
  if (!text || /\s/.test(text)) return null;
  const hasScheme = /^[a-z][a-z0-9+.-]*:/i.test(text) && !/^[^/]*:\d/.test(text);
  const full = hasScheme ? text : /^[^@/]+@[^@/]+\.[^@/]+$/.test(text) ? `mailto:${text}` : /^(?:[^/@]+\.[^/@.]+|localhost)(?::\d+)?(?:[/?#]|$)/.test(text) ? `https://${text}` : '';
  return isLink(full) ? full : null;
}

/** A picture the page may load: one of the app's own files, or one inside the document. The page never fetches from the network. */
export const isShownPicture = (src: string) => /^(?:data:image\/|blob:)/i.test(src) ||
  // Browsers drop spaces before an address, and line breaks and tabs anywhere in it.
  (!/^\s|[\u0000-\u001f\u007f]/.test(src) && !/^[a-z][a-z0-9+.-]*:/i.test(src) && !/^[/\\]{2}/.test(src) && !src.split(/[/\\]/).includes('..'));

/** What a file of the app is, by its name or by what it says itself. */
export function mediaOf(src: string): 'photo' | 'video' | 'sound' {
  const kind = src.match(/^data:(video|audio)\//i)?.[1]?.toLowerCase(), name = src.startsWith('data:') ? '' : src.split(/[?#]/)[0]!;
  return kind === 'video' || /\.(?:mp4|m4v|mov)$/i.test(name) ? 'video' : kind === 'audio' || /\.(?:mp3|m4a|aac|wav|aiff?|caf|flac)$/i.test(name) ? 'sound' : 'photo';
}
/** A picture, film or sound the page may load. */
export const isShown = (src: string) => isShownPicture(src) || /^data:(?:video|audio)\//i.test(src);

export type WebVideo = { site: 'YouTube' | 'Vimeo' | 'Loom'; player: string };

/** The player of a video on one of the sites that let other apps play theirs. Null for any other address. */
export function webVideo(address: string): WebVideo | null {
  if (!isLink(address)) return null;
  const { hostname, pathname, searchParams, hash } = new URL(address), host = hostname.replace(/^(?:www|m|music)\./, ''), [first = '', second = '', third = ''] = pathname.slice(1).split('/');
  if (['youtube.com', 'youtube-nocookie.com', 'youtu.be'].includes(host)) {
    const id = host === 'youtu.be' ? first : first === 'watch' ? (searchParams.get('v') ?? '') : ['shorts', 'live', 'embed'].includes(first) ? second : '';
    const start = seconds(searchParams.get('t') ?? searchParams.get('start') ?? '');
    return /^[\w-]{11}$/.test(id) ? { site: 'YouTube', player: `https://www.youtube-nocookie.com/embed/${id}?autoplay=1${start ? `&start=${start}` : ''}` } : null;
  }
  if (host === 'vimeo.com' || host === 'player.vimeo.com') {
    const [id, key] = first === 'video' ? [second, searchParams.get('h') ?? ''] : [first, second || (searchParams.get('h') ?? '')], start = seconds(hash.replace(/^#t=/, ''));
    return /^\d{5,12}$/.test(id) && /^[\da-f]*$/.test(key) && !third ? { site: 'Vimeo', player: `https://player.vimeo.com/video/${id}?autoplay=1&dnt=1${key ? `&h=${key}` : ''}${start ? `#t=${start}s` : ''}` } : null;
  }
  if (host === 'loom.com') return ['share', 'embed'].includes(first) && /^[\da-f]{32}$/.test(second) ? { site: 'Loom', player: `https://www.loom.com/embed/${second}?autoplay=1` } : null;
  return null;
}

/** `90`, `90s` or `1h2m3s`. */
function seconds(text: string) {
  const [, hours = 0, minutes = 0, rest = 0] = text.match(/^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s?)?$/) ?? [];
  return Number(hours) * 3600 + Number(minutes) * 60 + Number(rest);
}
