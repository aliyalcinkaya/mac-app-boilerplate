import { AutoLinkPlugin } from '@lexical/react/LexicalAutoLinkPlugin';
import { CheckListPlugin } from '@lexical/react/LexicalCheckListPlugin';
import { createLexicalComposerContext, LexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { ContentEditable } from '@lexical/react/LexicalContentEditable';
import { LexicalErrorBoundary } from '@lexical/react/LexicalErrorBoundary';
import { LinkPlugin } from '@lexical/react/LexicalLinkPlugin';
import { ListPlugin } from '@lexical/react/LexicalListPlugin';
import { RichTextPlugin } from '@lexical/react/LexicalRichTextPlugin';
import { useLexicalEditable } from '@lexical/react/useLexicalEditable';
import { mergeRegister } from '@lexical/utils';
import { $createParagraphNode, $getRoot, $isParagraphNode, type LexicalEditor } from 'lexical';
import { useEffect, useMemo, useState, useSyncExternalStore, type MouseEvent, type Ref } from 'react';
import { isLink } from './addresses';
import { PhotoDrops } from './blocks/image';
import { registerPaste } from './blocks/paste';
import { registerToggle } from './blocks/toggle';
import { registerCursor, registerShortcuts, registerTab } from './blocks/typing';
import { onNotice } from './notice';
import { send, type Incoming } from './protocol';
import type { Session } from './session';
import { t } from './texts';
import { FindBar, type Finder } from './tools/find';
import { addressOf, LinkEditor, matchers } from './tools/link';
import { MentionMenu } from './tools/mention';
import { SlashMenu } from './tools/slash';
import { Toolbar } from './tools/toolbar';
import { VideoForm } from './tools/video';

/** A click below the last block starts a line there. */
function writeBelow(editor: LexicalEditor) {
  editor.update(() => {
    const last = $getRoot().getLastChild();
    if ($isParagraphNode(last) && last.isEmpty()) return void last.selectEnd();
    const line = $createParagraphNode();
    $getRoot().append(line);
    line.selectEnd();
  });
  editor.focus();
}

export function App({ session, settings, finder }: { session: Session; settings: Incoming['configure']; finder: Ref<Finder> }) {
  const { editor } = session;
  const context = useMemo(() => [editor, createLexicalComposerContext(null, null)] as [LexicalEditor, ReturnType<typeof createLexicalComposerContext>], [editor]);
  useEffect(() => mergeRegister(session.start(), registerToggle(editor), registerCursor(editor), registerTab(editor), registerPaste(editor), registerShortcuts(editor)), [session, editor]);

  function click(event: MouseEvent<HTMLElement>) {
    const target = event.target as Element, link = target.closest('a');
    if (link) {
      event.preventDefault();
      if (event.metaKey || !editor.isEditable()) send('openLink', { url: addressOf(editor, link) });
      return;
    }
    const last = event.currentTarget.lastElementChild;
    if (target === event.currentTarget && editor.isEditable() && last && event.clientY > last.getBoundingClientRect().bottom && getSelection()?.isCollapsed) writeBelow(editor);
  }
  return (
    <LexicalComposerContext.Provider value={context}>
      <div className="top">
        <Tools session={session} hasToolbar={settings.toolbar !== false} />
        <FindBar editor={editor} ref={finder} />
      </div>
      <main>
        <RichTextPlugin
          contentEditable={
            <ContentEditable className="page" spellCheck aria-label={settings.label ?? t('document')} onClick={click}
              onMouseOver={(event) => {
                const link = (event.target as Element).closest('a');
                if (link && !link.closest('.panel')) link.title = editor.isEditable() ? t('openHint', { address: addressOf(editor, link) }) : addressOf(editor, link);
              }} />
          }
          placeholder={<p className="placeholder" aria-hidden>{settings.placeholder ?? t('placeholder')}</p>}
          ErrorBoundary={LexicalErrorBoundary}
        />
      </main>
      <ListPlugin />
      <CheckListPlugin />
      <LinkPlugin validateUrl={isLink} />
      <AutoLinkPlugin matchers={matchers} />
      <SlashMenu />
      {settings.links && <MentionMenu />}
      <LinkEditor />
      <VideoForm />
      <PhotoDrops />
      <Notice />
    </LexicalComposerContext.Provider>
  );
}

function Tools({ session, hasToolbar }: { session: Session; hasToolbar: boolean }) {
  const state = useSyncExternalStore(session.watch, () => session.state);
  const editable = useLexicalEditable();
  return hasToolbar && editable ? <Toolbar editor={session.editor} state={state} /> : null;
}

function Notice() {
  const [message, setMessage] = useState('');
  useEffect(() => {
    let timer = 0;
    const stop = onNotice((text) => {
      setMessage(text);
      clearTimeout(timer);
      timer = window.setTimeout(() => setMessage(''), 5000);
    });
    return () => (clearTimeout(timer), stop());
  }, []);
  return <p className="notice" role="status" data-on={!!message || undefined}>{message}</p>;
}
