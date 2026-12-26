import { Command as Parts } from 'cmdk';
import { Search } from 'lucide-react';
import type { ComponentProps } from 'react';

/** A list with a search field above it. */
export const Command = (props: ComponentProps<typeof Parts>) => <Parts className="command" loop {...props} />;
export function CommandInput(props: ComponentProps<typeof Parts.Input>) {
  return (
    <div className="command-search">
      <Search aria-hidden />
      <Parts.Input {...props} />
    </div>
  );
}
export const CommandList = (props: ComponentProps<typeof Parts.List>) => <Parts.List className="command-list" {...props} />;
export const CommandEmpty = (props: ComponentProps<typeof Parts.Empty>) => <Parts.Empty className="menu-empty" {...props} />;
export const CommandGroup = (props: ComponentProps<typeof Parts.Group>) => <Parts.Group className="command-group" {...props} />;
export const CommandItem = (props: ComponentProps<typeof Parts.Item>) => <Parts.Item className="menu-item" {...props} />;
export const CommandSeparator = () => <Parts.Separator className="menu-line" />;
