import { GlobalRegistrator } from '@happy-dom/global-registrator';

// One page for all tests, because the editor remembers the one it was loaded with.
GlobalRegistrator.register({ url: 'shell-web://local/' });

// A browser tells of a new selection later, once, and only when it is another one. This page tells at once, in the middle of the change that made it.
const dispatch = document.dispatchEvent.bind(document), place = () => {
  const chosen = getSelection();
  return [chosen?.anchorNode, chosen?.anchorOffset, chosen?.focusNode, chosen?.focusOffset];
};
let told = place(), isWaiting = false;
document.dispatchEvent = (event) => {
  if (event.type !== 'selectionchange') return dispatch(event);
  if (!isWaiting) setTimeout(() => {
    isWaiting = false;
    if (place().every((part, at) => part === told[at])) return;
    told = place();
    dispatch(event);
  });
  return (isWaiting = true);
};

export const pause = (time = 0) => new Promise((done) => setTimeout(done, time));
