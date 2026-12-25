const svg = (body: string) => `data:image/svg+xml,${encodeURIComponent(
  `<svg xmlns="http://www.w3.org/2000/svg" width="192" height="192" viewBox="0 0 24 24">${body}</svg>`)}`;

const strokes = {
  rewrite: '<path d="m5 19 3-1 11-11-3-3L5 15v4Z"/><path d="m14 6 3 3M5 5v4M3 7h4m12 7v6m-3-3h6"/>',
  translate: '<path d="M3 5h12M9 3v2m-4 3c1 4 4 7 8 9M13 5c-1 6-4 10-10 13m11 3 4-11 4 11m-6-4h4"/>',
  image: '<rect x="3" y="3" width="18" height="18" rx="4"/><circle cx="8" cy="8" r="1"/><path d="m3 17 6-6 4 4 3-3 5 5"/>',
  video: '<rect x="2.5" y="5" width="13" height="14" rx="3.5"/><path d="m15.5 10.5 6-3.5v10l-6-3.5"/>',
  voice: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v3"/>',
  captions: '<rect x="2.5" y="5" width="19" height="14" rx="3.5"/><path d="M6.5 11h4m3 0h4m-11 4h7m3 0h1"/>',
  draft: '<path d="M6 3h8l5 5v13H6a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1Z"/><path d="M14 3v5h5M8.5 13h7m-7 4h5"/>',
  post: '<path d="M21 3 10.5 13.5M21 3l-6.5 18-4-7.5L3 9.5 21 3Z"/>',
  web: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c5 5.5 5 12.5 0 18-5-5.5-5-12.5 0-18"/>',
  report: '<path d="M12 3c.8 5 3 7.2 8 8-5 .8-7.2 3-8 8-.8-5-3-7.2-8-8 5-.8 7.2-3 8-8ZM19 17v4m-2-2h4"/>',
};
export type IconName = keyof typeof strokes;

const cache = new Map<string, string>();
/** The renderer caches decoded images by URL, so each icon and color pair resolves to one string. */
export function icon(name: IconName, color: string) {
  const key = name + color;
  let source = cache.get(key);
  if (!source) cache.set(key, source = svg(`<g fill="none" stroke="${color}" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${strokes[name]}</g>`));
  return source;
}

export const check = svg('<circle cx="12" cy="12" r="12" fill="#195542"/><path d="m6.8 12.4 3.5 3.5 7-7.3" fill="none" stroke="#fff" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>');

// The same glyphs the Mac app uses for its connected accounts.
export const platforms = [
  svg('<path fill="#111" fill-rule="evenodd" d="M1 2h6.8l5.4 7.3L19.5 2h2.9l-7.9 9.1L22.6 22h-6.8l-5.9-8L3 22H.2l8.4-9.8L1 2Zm4 2 11.8 16h1.8L6.8 4Z"/>'),
  svg('<path fill="none" stroke="#111" stroke-width="2.35" stroke-linecap="round" d="M20.6 8C19.4 3.8 16.6 1.8 12 1.8 5.7 1.8 3 6.2 3 12s2.8 10.2 9 10.2c5.4 0 8.5-2.9 8.5-6.1 0-3.5-3.2-5.5-8-5.5-5.3 0-5.3 5.9-.8 5.9 3 0 4.3-2.3 4.3-5.7 0-4.5-4.4-6-7.1-3.1"/>'),
  svg('<g fill="none" stroke="#d3377c" stroke-width="2.4"><rect x="2" y="2" width="20" height="20" rx="5.8"/><circle cx="12" cy="12" r="4.7"/></g><circle cx="17.9" cy="6.1" r="1.5" fill="#d3377c"/>'),
  svg('<path fill="#1877f2" d="M10 23a11 11 0 1 1 4 0v-8h3l.6-3.8H14V9c0-1.3.5-1.9 2-1.9h1.8V3.8c-.9-.2-1.9-.3-3-.3C11.6 3.5 10 5.4 10 8.6v2.6H7v3.8h3Z"/>'),
  svg('<path fill="#0a66c2" fill-rule="evenodd" d="M3 1h18q2 0 2 2v18q0 2-2 2H3q-2 0-2-2V3q0-2 2-2ZM4 9h3.4v11H4Zm1.7-5.4a2 2 0 1 0 0 4 2 2 0 1 0 0-4ZM9.8 9v11h3.4v-6c0-3.1 3.7-3.3 3.7 0v6h3.4v-6.6c0-5.6-5.1-5.6-7.2-3V9Z"/>'),
  svg('<path fill="#f03" fill-rule="evenodd" d="M12 4C1 4 .5 4.5.5 12S1 20 12 20s11.5-.5 11.5-8S23 4 12 4ZM10 8v8l7-4Z"/>'),
  svg('<path fill="#111" d="M13 1h4c.3 3.3 2.3 5.4 5.5 5.7v4.1A10 10 0 0 1 17 9v7a7 7 0 1 1-8-6.9h1.6v4.2A3 3 0 1 0 13 16Z"/>'),
];
