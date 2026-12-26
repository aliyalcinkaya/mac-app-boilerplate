type Listener = (message: string) => void;
let listener: Listener = () => {};

/** Tells the person why something they tried did not happen. The page shows it and VoiceOver speaks it. */
export const notify = (message: string) => listener(message);
export function onNotice(show: Listener) {
  listener = show;
  return () => {
    if (listener === show) listener = () => {};
  };
}
