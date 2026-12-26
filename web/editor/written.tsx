import { Fragment, memo } from 'react';
import { isLink } from './addresses';
import { readInline } from './markdown/inline';

/** One line of Markdown as it reads: bold, links and so on, never blocks or pictures. */
export const Written = memo(function Written({ text }: { text: string }) {
  return readInline(text).map(({ text: part, marks }, at) => {
    if (part === '\n') return <br key={at} />;
    let shown = <>{part}</>;
    if (marks.code) shown = <code>{shown}</code>;
    if (marks.underline) shown = <u>{shown}</u>;
    if (marks.strike) shown = <s>{shown}</s>;
    if (marks.italic) shown = <em>{shown}</em>;
    if (marks.bold) shown = <strong>{shown}</strong>;
    if (marks.link && isLink(marks.link.url)) shown = <a href={marks.link.url}>{shown}</a>;
    return <Fragment key={at}>{shown}</Fragment>;
  });
});
