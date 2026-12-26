import { Popover as Parts } from 'radix-ui';
import type { ComponentProps } from 'react';

export const Popover = Parts.Root;
export const PopoverTrigger = Parts.Trigger;
export const PopoverAnchor = Parts.Anchor;

export function PopoverContent({ className = '', ...props }: ComponentProps<typeof Parts.Content>) {
  return (
    <Parts.Portal>
      <Parts.Content align="start" sideOffset={4} collisionPadding={8} className={`panel ${className}`} {...props} />
    </Parts.Portal>
  );
}
