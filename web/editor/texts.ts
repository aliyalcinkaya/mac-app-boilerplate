import english from './texts.json';

export type Text = keyof typeof english;
let texts: Record<Text, string> = english;

/** Takes the app's translations. What is missing stays English. */
export function setTexts(own: Partial<Record<string, string>> = {}) {
  const known = Object.entries(own).filter(([key, text]) => key in english && typeof text === 'string');
  texts = { ...english, ...Object.fromEntries(known) };
}

export const t = (key: Text, values: Record<string, string | number> = {}) => texts[key].replace(/\{(\w+)\}/g, (whole, name: string) => String(values[name] ?? whole));
