import { Check, ChevronRight } from 'lucide-react';
import { DropdownMenu as Parts } from 'radix-ui';
import type { ComponentProps, ReactNode } from 'react';

export const Menu = Parts.Root;
export const MenuTrigger = Parts.Trigger;
export const MenuSeparator = () => <Parts.Separator className="menu-line" />;

export function MenuContent(props: ComponentProps<typeof Parts.Content>) {
  return (
    <Parts.Portal>
      <Parts.Content align="start" sideOffset={4} collisionPadding={8} className="panel menu" {...props} />
    </Parts.Portal>
  );
}
export const MenuItem = (props: ComponentProps<typeof Parts.Item>) => <Parts.Item className="menu-item" {...props} />;

export function MenuCheck({ children, ...props }: ComponentProps<typeof Parts.CheckboxItem>) {
  return (
    <Parts.CheckboxItem className="menu-item" {...props}>
      {children}
      <Parts.ItemIndicator className="menu-end"><Check /></Parts.ItemIndicator>
    </Parts.CheckboxItem>
  );
}

/** One of several, such as a text style. */
export function MenuChoice({ children, ...props }: ComponentProps<typeof Parts.RadioItem>) {
  return (
    <Parts.RadioItem className="menu-item" {...props}>
      {children}
      <Parts.ItemIndicator className="menu-end"><Check /></Parts.ItemIndicator>
    </Parts.RadioItem>
  );
}
export const MenuChoices = Parts.RadioGroup;

/** A menu inside a menu. */
export function MenuInside({ name, children }: { name: ReactNode; children: ReactNode }) {
  return (
    <Parts.Sub>
      <Parts.SubTrigger className="menu-item">{name}<ChevronRight className="menu-end" /></Parts.SubTrigger>
      <Parts.Portal><Parts.SubContent sideOffset={6} collisionPadding={8} className="panel menu">{children}</Parts.SubContent></Parts.Portal>
    </Parts.Sub>
  );
}
