// The page's components: Radix primitives (what shadcn/ui wraps) restyled with Fennec's tokens, as the
// style guide's Web section says. Classes are in index.css.
import { AlertDialog, Checkbox as RCheckbox, Dialog, Popover } from "radix-ui";
import { type ReactNode, useEffect, useRef, useState } from "react";

// SF Symbol stand-ins, 16 × 16, in currentColor (from the wireframes).
const stroke = { fill: "none", stroke: "currentColor", strokeWidth: 1.5, strokeLinecap: "round", strokeLinejoin: "round" } as const;
const S = ({ children, fill }: { children: ReactNode; fill?: boolean }) => (
  <svg viewBox="0 0 16 16" aria-hidden="true" focusable="false" {...(fill ? { fill: "currentColor" } : stroke)}>
    {children}
  </svg>
);
const ICONS = {
  circle: (
    <S>
      <circle cx="8" cy="8" r="6.25" />
    </S>
  ),
  dashed: (
    <S>
      <circle cx="8" cy="8" r="6.25" strokeDasharray="2.6 2.2" />
    </S>
  ),
  done: (
    <S fill>
      <circle cx="8" cy="8" r="7.25" />
      <path d="M4.8 8.3l2.2 2.2 4.3-4.6" stroke="var(--surface)" strokeWidth="1.7" fill="none" strokeLinecap="round" strokeLinejoin="round" />
    </S>
  ),
  failed: (
    <S fill>
      <circle cx="8" cy="8" r="7.25" />
      <path d="M5.6 5.6l4.8 4.8M10.4 5.6l-4.8 4.8" stroke="var(--surface)" strokeWidth="1.7" strokeLinecap="round" />
    </S>
  ),
  leftout: (
    <S>
      <circle cx="8" cy="8" r="6.25" />
      <path d="M5 8h6" />
    </S>
  ),
  warning: (
    <S fill>
      <path d="M8 1.2L15.2 14.2H.8z" />
      <path d="M8 5.6v4.2M8 11.6v.4" stroke="var(--surface)" strokeWidth="1.6" strokeLinecap="round" />
    </S>
  ),
  eye: (
    <S>
      <path d="M1.2 8s2.5-4.6 6.8-4.6S14.8 8 14.8 8s-2.5 4.6-6.8 4.6S1.2 8 1.2 8z" />
      <circle cx="8" cy="8" r="2" />
    </S>
  ),
  globe: (
    <S>
      <circle cx="8" cy="8" r="6.25" />
      <path d="M1.8 8h12.4M8 1.75c-3.2 3.6-3.2 8.9 0 12.5M8 1.75c3.2 3.6 3.2 8.9 0 12.5" />
    </S>
  ),
  pencil: (
    <S>
      <path d="M10.6 2.6l2.8 2.8-7.6 7.6-3.4.6.6-3.4z" />
    </S>
  ),
  play: (
    <S fill>
      <path d="M4.5 2.6v10.8L13.2 8z" />
    </S>
  ),
  pause: (
    <S fill>
      <rect x="3.6" y="2.6" width="3" height="10.8" rx=".8" />
      <rect x="9.4" y="2.6" width="3" height="10.8" rx=".8" />
    </S>
  ),
  info: (
    <S>
      <circle cx="8" cy="8" r="6.6" />
      <path d="M8 7.2v4.2" />
      <circle cx="8" cy="4.9" r=".5" fill="currentColor" />
    </S>
  ),
  search: (
    <S>
      <circle cx="7" cy="7" r="4.6" />
      <path d="M10.4 10.4l3.8 3.8" />
    </S>
  ),
  up: (
    <S>
      <path d="M8 13V3M4 7l4-4 4 4" />
    </S>
  ),
  down: (
    <S>
      <path d="M8 3v10M4 9l4 4 4-4" />
    </S>
  ),
  shut: (
    <S>
      <path d="M6 3.5l4.5 4.5L6 12.5" />
    </S>
  ),
  shown: (
    <S>
      <path d="M3.5 6l4.5 4.5L12.5 6" />
    </S>
  ),
  check: (
    <S>
      <path d="M3.5 8.5l3 3 6-7" />
    </S>
  ),
  star: (
    <S fill>
      <path d="M8 1.3l2 4.3 4.6.5-3.4 3.1 1 4.6L8 11.5l-4.2 2.3 1-4.6L1.4 6.1 6 5.6z" />
    </S>
  ),
  lock: (
    <S>
      <rect x="3" y="7" width="10" height="7" rx="1.5" />
      <path d="M5.2 7V5a2.8 2.8 0 015.6 0v2" />
    </S>
  ),
  spinner: (
    <S>
      <circle cx="8" cy="8" r="6" opacity=".25" />
      <path d="M8 2a6 6 0 016 6" />
    </S>
  ),
  close: (
    <S>
      <path d="M4 4l8 8M12 4l-8 8" />
    </S>
  ),
  filter: (
    <S>
      <path d="M2 3.5h12M4.5 8h7M7 12.5h2" />
    </S>
  ),
  history: (
    <S>
      <path d="M2.5 8a5.5 5.5 0 105.5-5.5A5.6 5.6 0 003.6 4.8" />
      <path d="M3.2 2.2v2.8H6M8 5v3.2l2.2 1.4" />
    </S>
  ),
  seen: (
    <S>
      <path d="M2.5 8.5l3 3 8-8" />
    </S>
  ),
  picked: (
    <S fill>
      <rect x="1.5" y="1.5" width="13" height="13" rx="3" />
      <path d="M4.5 8.3l2.3 2.3 4.7-5" stroke="var(--surface)" strokeWidth="1.7" fill="none" strokeLinecap="round" strokeLinejoin="round" />
    </S>
  ),
} satisfies Record<string, ReactNode>;
export type IconName = keyof typeof ICONS;

/** A glyph; decorative unless it has a label (then VoiceOver reads the label). */
export function Glyph({ name, tone = "", label, spin }: { name: IconName; tone?: "" | "success" | "danger" | "warning" | "sec" | "acc"; label?: string; spin?: boolean }) {
  return (
    <span className={`g ${tone}${spin ? " spin" : ""}`} {...(label ? { role: "img", "aria-label": label, title: label } : { "aria-hidden": true })}>
      {ICONS[name]}
    </span>
  );
}

export const KeyCap = ({ k, small }: { k: string; small?: boolean }) => (
  <kbd className={`kc${small ? " sm" : ""}`} aria-hidden="true">
    {k}
  </kbd>
);

type BtnProps = {
  children: ReactNode;
  k?: string; // the key cap, as in "Approve ⌘↩"
  shortcut?: string; // aria-keyshortcuts, e.g. "Meta+Enter"
  kind?: "" | "primary" | "danger";
  compact?: boolean;
  disabled?: boolean;
  onClick?: () => void;
  className?: string;
  id?: string;
  label?: string;
};

export function Btn({ children, k, shortcut, kind = "", compact, disabled, onClick, className = "", id, label }: BtnProps) {
  return (
    <button
      type="button"
      id={id}
      className={`btn ${kind}${compact ? " compact" : ""} ${className}`}
      disabled={disabled}
      onClick={onClick}
      aria-keyshortcuts={shortcut}
      aria-label={label}
      title={k ? `${typeof children === "string" ? children : (label ?? "")} ${k}`.trim() : undefined}
    >
      {children}
      {k && <KeyCap k={k} />}
    </button>
  );
}

/**
 * ⓘ: an explanation that isn't needed to use the screen. Opens on hover, keyboard focus or click, and
 * closes on Esc (the style guide's Principles, 6).
 */
export function Info({ label, children }: { label: string; children: ReactNode }) {
  const [open, setOpen] = useState(false);
  const timer = useRef<number | undefined>(undefined);
  const hold = () => window.clearTimeout(timer.current);
  const later = () => {
    hold();
    timer.current = window.setTimeout(() => setOpen(false), 250);
  };
  useEffect(() => hold, []);
  return (
    <Popover.Root open={open} onOpenChange={setOpen}>
      <Popover.Trigger
        className="info"
        aria-label={label}
        onPointerEnter={(e) => {
          if (e.pointerType === "mouse") {
            hold();
            setOpen(true);
          }
        }}
        onPointerLeave={(e) => e.pointerType === "mouse" && later()}
        onFocus={(e) => e.currentTarget.matches(":focus-visible") && setOpen(true)}
        onBlur={() => setOpen(false)}
      >
        <Glyph name="info" />
      </Popover.Trigger>
      <Popover.Portal>
        <Popover.Content className="popover" sideOffset={6} collisionPadding={16} onOpenAutoFocus={(e) => e.preventDefault()} onPointerEnter={hold} onPointerLeave={later} aria-label={label}>
          {children}
        </Popover.Content>
      </Popover.Portal>
    </Popover.Root>
  );
}

/** A progress bar: a label, a count with tabular digits and an accent fill. No percentages. */
export function Bar({ label, count, of, done }: { label: ReactNode; count: string; of: number; done: number }) {
  const frac = of > 0 ? Math.min(1, Math.max(0, done / of)) : 0;
  return (
    <div className="pbar">
      <div className="pb-top">
        <span>{label}</span>
        <span className="count">{count}</span>
      </div>
      <div className="track" aria-hidden="true">
        <i style={{ width: `${(frac * 100).toFixed(1)}%` }} />
      </div>
    </div>
  );
}

export function Checkbox({ checked, onChange, label, labelledBy, disabled }: { checked: boolean; onChange?: (v: boolean) => void; label?: string; labelledBy?: string; disabled?: boolean }) {
  return (
    <RCheckbox.Root className="cb" checked={checked} onCheckedChange={(v) => onChange?.(v === true)} aria-label={label} aria-labelledby={labelledBy} disabled={disabled}>
      <RCheckbox.Indicator>{ICONS.check}</RCheckbox.Indicator>
    </RCheckbox.Root>
  );
}

/**
 * Dialogs opened from a key have no trigger to go back to: the focus returns to what had it when the
 * dialog opened (the style guide's Focus and keyboard).
 */
function useReturnFocus(open: boolean) {
  const back = useRef<HTMLElement | null>(null);
  const was = useRef(false);
  if (open && !was.current && document.activeElement instanceof HTMLElement) back.current = document.activeElement;
  was.current = open;
  return (e: Event) => {
    e.preventDefault();
    if (back.current?.isConnected) back.current.focus({ preventScroll: true });
  };
}

/**
 * A question before acting (Alert dialog): the safe choice is the default and has the focus; Esc is the
 * safe choice too. `act` is the other button, danger or primary.
 */
export function Ask({
  open,
  onOpenChange,
  title,
  children,
  safe,
  safeKey,
  act,
  actKind = "danger",
  onAct,
  safePrimary = true,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: string;
  children?: ReactNode;
  safe: string;
  safeKey?: string;
  act: string;
  actKind?: "danger" | "primary";
  onAct: () => void;
  safePrimary?: boolean;
}) {
  const onClose = useReturnFocus(open);
  return (
    <AlertDialog.Root open={open} onOpenChange={onOpenChange}>
      <AlertDialog.Portal>
        <AlertDialog.Overlay className="scrim" />
        <AlertDialog.Content className="dialog" onCloseAutoFocus={onClose}>
          <AlertDialog.Title asChild>
            <h2>{title}</h2>
          </AlertDialog.Title>
          <AlertDialog.Description asChild>
            <div>{children}</div>
          </AlertDialog.Description>
          <div className="foot">
            {actKind === "danger" && (
              <AlertDialog.Action asChild>
                <button type="button" className="btn danger" onClick={onAct}>
                  {act}
                </button>
              </AlertDialog.Action>
            )}
            <AlertDialog.Cancel asChild>
              <button type="button" className={`btn${safePrimary ? " primary" : ""}`}>
                {safe}
                {safeKey && <KeyCap k={safeKey} />}
              </button>
            </AlertDialog.Cancel>
            {actKind === "primary" && (
              <AlertDialog.Action asChild>
                <button type="button" className="btn primary" onClick={onAct}>
                  {act}
                </button>
              </AlertDialog.Action>
            )}
          </div>
        </AlertDialog.Content>
      </AlertDialog.Portal>
    </AlertDialog.Root>
  );
}

/** A dialog that isn't destructive (Keys, Replace the token, the new key): Esc closes it and returns the focus. */
export function Modal({ open, onOpenChange, title, children, className = "", head }: { open: boolean; onOpenChange: (open: boolean) => void; title: string; children: ReactNode; className?: string; head?: ReactNode }) {
  const onClose = useReturnFocus(open);
  return (
    <Dialog.Root open={open} onOpenChange={onOpenChange}>
      <Dialog.Portal>
        <Dialog.Overlay className="scrim" />
        <Dialog.Content className={`dialog ${className}`} aria-describedby={undefined} onCloseAutoFocus={onClose}>
          <div className="row">
            <Dialog.Title asChild>
              <h2 style={{ margin: 0 }}>{title}</h2>
            </Dialog.Title>
            <span className="spacer" />
            {head}
            <Dialog.Close className="info" aria-label="Close">
              <Glyph name="close" />
            </Dialog.Close>
          </div>
          {children}
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
}
