import { $createQuoteNode, $isQuoteNode, QuoteNode } from '@lexical/rich-text';
import { $getNodeByKey, $getState, $setState, createState, type LexicalEditor } from 'lexical';
import { isCallout, type Callout } from '../markdown/document';
import { t } from '../texts';

// A callout is a quote that knows its kind.

const callout = createState('callout', { parse: (value): Callout | '' => (isCallout(value) ? value : '') });

export const $calloutOf = (node: QuoteNode): Callout | null => $getState(node, callout) || null;
export const $createCallout = (kind: Callout) => $setState($createQuoteNode(), callout, kind);

/** Writes the kind on the page, where the styles turn it into a colored box with a name. */
export const registerCallouts = (editor: LexicalEditor) =>
  editor.registerMutationListener(QuoteNode, (changes) => {
    editor.read(() => {
      for (const [key, change] of changes) {
        const node = change === 'destroyed' ? null : $getNodeByKey(key), element = editor.getElementByKey(key);
        if (!$isQuoteNode(node) || !element) continue;
        const kind = $calloutOf(node);
        if (kind) Object.assign(element.dataset, { callout: kind, name: t(kind) });
        else for (const name of ['callout', 'name']) delete element.dataset[name];
      }
    });
  });
