import { useState } from "react";
import { copyText } from "../lib/share";
import { useFlash } from "../lib/hooks";
import { Icon } from "./Icon";

/** Copy with visible confirmation. The clipboard write starts inside the tap handler. */
export function CopyButton({
  text,
  label = "Copy",
  className = "btn",
  ariaLabel,
}: {
  text: string;
  label?: string;
  className?: string;
  ariaLabel?: string;
}) {
  const [copied, flash] = useFlash();
  const [failed, setFailed] = useState(false);
  const onClick = () => {
    setFailed(false);
    copyText(text).then((ok) => (ok ? flash() : setFailed(true)));
  };
  return (
    <button type="button" className={`${className}${copied ? " is-done" : ""}`} onClick={onClick} aria-label={ariaLabel}>
      <Icon name={copied ? "check" : "copy"} />
      <span aria-live="polite">{copied ? "Copied" : failed ? "Select & copy" : label}</span>
    </button>
  );
}
